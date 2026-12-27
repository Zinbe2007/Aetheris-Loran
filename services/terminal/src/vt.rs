//! Pure Rust VT100/ANSI terminal screen & scrollback buffer.
//! Supports streaming UTF-8 decoding, CJK double-width character accounting,
//! basic 16/256/truecolor SGR attributes, cursor movement, erase, scrollback,
//! alternate screen buffer, and OSC title updates. Zero unsafe code.

use serde::Serialize;
use std::collections::VecDeque;

const DEFAULT_SCROLLBACK_LIMIT: usize = 4000;

/// Compact representation of a cell's style attributes.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct CellStyle {
    /// Foreground color packed as:
    ///   0 = default
    ///   1..=16 = ANSI 16 color (index + 1)
    ///   17..=272 = xterm 256 color (index + 17)
    ///   0x01_00_00_00 | 0xRRGGBB = truecolor RGB
    pub fg: u32,
    pub bg: u32,
    pub bold: bool,
    pub dim: bool,
    pub italic: bool,
    pub underline: bool,
    pub inverse: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Cell {
    pub ch: char,
    pub width: u8, // 0 = continuation cell of wide char, 1 = normal, 2 = CJK wide
    pub style: CellStyle,
}

impl Default for Cell {
    fn default() -> Self {
        Self {
            ch: ' ',
            width: 1,
            style: CellStyle::default(),
        }
    }
}

/// Serializable style span for efficient JSON snapshots to UI frontends.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct RenderSpan {
    pub text: String,
    #[serde(skip_serializing_if = "is_zero")]
    pub fg: u32,
    #[serde(skip_serializing_if = "is_zero")]
    pub bg: u32,
    #[serde(skip_serializing_if = "is_false")]
    pub bold: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub dim: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub italic: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub underline: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub inverse: bool,
}

fn is_zero(v: &u32) -> bool {
    *v == 0
}

fn is_false(v: &bool) -> bool {
    !*v
}

#[derive(Debug, Clone, Serialize)]
pub struct TerminalSnapshot {
    pub cols: usize,
    pub rows: usize,
    pub cursor_row: usize,
    pub cursor_col: usize,
    pub cursor_visible: bool,
    pub title: String,
    pub scroll_offset: usize,
    pub max_scroll: usize,
    pub alt_screen: bool,
    pub lines: Vec<Vec<RenderSpan>>,
    pub plain_lines: Vec<String>,
}

/// Approximate terminal display width (wcwidth) covering ASCII, Latin, box drawing,
/// and CJK Unified Ideographs / Hangul / Kana / Fullwidth forms.
pub fn char_display_width(ch: char) -> u8 {
    let cp = ch as u32;
    if cp == 0 || cp < 0x20 || (0x7f..0xa0).contains(&cp) {
        return 0;
    }
    // Combining diacritical marks
    if (0x0300..=0x036f).contains(&cp)
        || (0x1ab0..=0x1aff).contains(&cp)
        || (0x1dc0..=0x1dff).contains(&cp)
        || (0x20d0..=0x20ff).contains(&cp)
        || (0xfe20..=0xfe2f).contains(&cp)
    {
        return 0;
    }
    // East Asian Wide / Fullwidth ranges
    if (0x1100..=0x115f).contains(&cp)
        || cp == 0x2329
        || cp == 0x232a
        || (0x2e80..=0x303e).contains(&cp)
        || (0x3040..=0x33bf).contains(&cp)
        || (0x3400..=0x4dbf).contains(&cp)
        || (0x4e00..=0xa4cf).contains(&cp)
        || (0xa960..=0xa97f).contains(&cp)
        || (0xac00..=0xd7a3).contains(&cp)
        || (0xf900..=0xfaff).contains(&cp)
        || (0xfe10..=0xfe19).contains(&cp)
        || (0xfe30..=0xfe6f).contains(&cp)
        || (0xff01..=0xff60).contains(&cp)
        || (0xffe0..=0xffe6).contains(&cp)
        || (0x1f300..=0x1f64f).contains(&cp)
        || (0x1f900..=0x1f9ff).contains(&cp)
        || (0x20000..=0x2fffd).contains(&cp)
        || (0x30000..=0x3fffd).contains(&cp)
    {
        return 2;
    }
    1
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ParseState {
    Normal,
    Escape,
    Csi,
    Osc,
    OscEsc,
    Charset,
}

#[derive(Debug, Clone)]
struct Screen {
    cols: usize,
    rows: usize,
    grid: Vec<Vec<Cell>>,
    scrollback: VecDeque<Vec<Cell>>,
    scrollback_limit: usize,
    cursor_row: usize,
    cursor_col: usize,
    saved_row: usize,
    saved_col: usize,
    pending_wrap: bool,
    scroll_top: usize,
    scroll_bottom: usize,
}

impl Screen {
    fn new(cols: usize, rows: usize, scrollback_limit: usize) -> Self {
        let cols = cols.max(10);
        let rows = rows.max(4);
        Self {
            cols,
            rows,
            grid: vec![vec![Cell::default(); cols]; rows],
            scrollback: VecDeque::new(),
            scrollback_limit,
            cursor_row: 0,
            cursor_col: 0,
            saved_row: 0,
            saved_col: 0,
            pending_wrap: false,
            scroll_top: 0,
            scroll_bottom: rows - 1,
        }
    }

    fn blank_row(cols: usize) -> Vec<Cell> {
        vec![Cell::default(); cols]
    }

    fn clamp_cursor(&mut self) {
        self.cursor_row = self.cursor_row.min(self.rows.saturating_sub(1));
        self.cursor_col = self.cursor_col.min(self.cols.saturating_sub(1));
    }

    fn scroll_up_region(&mut self, count: usize, save_history: bool) {
        let top = self.scroll_top.min(self.rows - 1);
        let bottom = self.scroll_bottom.min(self.rows - 1).max(top);
        for _ in 0..count {
            if top < self.grid.len() {
                let removed = self.grid.remove(top);
                if save_history && top == 0 && bottom == self.rows - 1 {
                    if self.scrollback.len() >= self.scrollback_limit {
                        self.scrollback.pop_front();
                    }
                    self.scrollback.push_back(removed);
                }
                self.grid.insert(bottom, Self::blank_row(self.cols));
            }
        }
    }

    fn scroll_down_region(&mut self, count: usize) {
        let top = self.scroll_top.min(self.rows - 1);
        let bottom = self.scroll_bottom.min(self.rows - 1).max(top);
        for _ in 0..count {
            if bottom < self.grid.len() {
                self.grid.remove(bottom);
                self.grid.insert(top, Self::blank_row(self.cols));
            }
        }
    }

    fn linefeed(&mut self, save_history: bool) {
        self.pending_wrap = false;
        if self.cursor_row == self.scroll_bottom {
            self.scroll_up_region(1, save_history);
        } else if self.cursor_row + 1 < self.rows {
            self.cursor_row += 1;
        }
    }

    fn reverse_index(&mut self) {
        self.pending_wrap = false;
        if self.cursor_row == self.scroll_top {
            self.scroll_down_region(1);
        } else if self.cursor_row > 0 {
            self.cursor_row -= 1;
        }
    }

    fn resize(&mut self, new_cols: usize, new_rows: usize) {
        let new_cols = new_cols.max(10);
        let new_rows = new_rows.max(4);
        if new_cols == self.cols && new_rows == self.rows {
            return;
        }

        // Preserve rows vertically without aggressive line-reflow surprises for TUIs.
        for row in &mut self.grid {
            row.resize(new_cols, Cell::default());
        }
        if new_rows > self.rows {
            let add = new_rows - self.rows;
            // Pull from scrollback first so shrinking then expanding recovers history.
            let pull = add.min(self.scrollback.len());
            for _ in 0..pull {
                if let Some(mut line) = self.scrollback.pop_back() {
                    line.resize(new_cols, Cell::default());
                    self.grid.insert(0, line);
                    self.cursor_row += 1;
                }
            }
            while self.grid.len() < new_rows {
                self.grid.push(Self::blank_row(new_cols));
            }
        } else if new_rows < self.rows {
            let remove_count = self.rows - new_rows;
            for _ in 0..remove_count {
                if self.cursor_row >= new_rows && !self.grid.is_empty() {
                    let top = self.grid.remove(0);
                    if self.scrollback.len() >= self.scrollback_limit {
                        self.scrollback.pop_front();
                    }
                    self.scrollback.push_back(top);
                    self.cursor_row = self.cursor_row.saturating_sub(1);
                } else {
                    self.grid.pop();
                }
            }
        }

        self.cols = new_cols;
        self.rows = new_rows;
        self.scroll_top = 0;
        self.scroll_bottom = new_rows - 1;
        self.pending_wrap = false;
        self.clamp_cursor();
    }

    fn put_char(&mut self, ch: char, style: CellStyle, save_history: bool) {
        let width = char_display_width(ch) as usize;
        if width == 0 {
            return;
        }
        if width == 2 && self.cols < 2 {
            return;
        }
        if self.pending_wrap {
            self.cursor_col = 0;
            self.linefeed(save_history);
        }
        if width == 2 && self.cursor_col + 1 >= self.cols {
            // Pad remaining column and wrap wide glyph to next line.
            self.grid[self.cursor_row][self.cursor_col] = Cell {
                ch: ' ',
                width: 1,
                style,
            };
            self.cursor_col = 0;
            self.linefeed(save_history);
        }

        // Clear any wide glyph fragment being overwritten.
        let r = self.cursor_row;
        let c = self.cursor_col;
        if self.grid[r][c].width == 0 && c > 0 {
            self.grid[r][c - 1] = Cell::default();
        }
        if self.grid[r][c].width == 2 && c + 1 < self.cols {
            self.grid[r][c + 1] = Cell::default();
        }

        self.grid[r][c] = Cell {
            ch,
            width: width as u8,
            style,
        };
        if width == 2 && c + 1 < self.cols {
            if self.grid[r][c + 1].width == 2 && c + 2 < self.cols {
                self.grid[r][c + 2] = Cell::default();
            }
            self.grid[r][c + 1] = Cell {
                ch: '\0',
                width: 0,
                style,
            };
        }

        if self.cursor_col + width >= self.cols {
            self.cursor_col = self.cols - 1;
            self.pending_wrap = true;
        } else {
            self.cursor_col += width;
        }
    }

    fn erase_in_line(&mut self, mode: u16, style: CellStyle) {
        let r = self.cursor_row;
        let blank = Cell {
            ch: ' ',
            width: 1,
            style,
        };
        match mode {
            0 => {
                for c in self.cursor_col..self.cols {
                    self.grid[r][c] = blank;
                }
            }
            1 => {
                let end = self.cursor_col.min(self.cols - 1);
                for cell in self.grid[r].iter_mut().take(end + 1) {
                    *cell = blank;
                }
            }
            2 => {
                for c in 0..self.cols {
                    self.grid[r][c] = blank;
                }
            }
            _ => {}
        }
    }

    fn erase_in_display(&mut self, mode: u16, style: CellStyle) {
        let blank = Cell {
            ch: ' ',
            width: 1,
            style,
        };
        match mode {
            0 => {
                self.erase_in_line(0, style);
                for r in (self.cursor_row + 1)..self.rows {
                    for c in 0..self.cols {
                        self.grid[r][c] = blank;
                    }
                }
            }
            1 => {
                for r in 0..self.cursor_row {
                    for c in 0..self.cols {
                        self.grid[r][c] = blank;
                    }
                }
                self.erase_in_line(1, style);
            }
            2 | 3 => {
                for r in 0..self.rows {
                    for c in 0..self.cols {
                        self.grid[r][c] = blank;
                    }
                }
                if mode == 3 {
                    self.scrollback.clear();
                }
            }
            _ => {}
        }
    }
}

pub struct TerminalBuffer {
    primary: Screen,
    alternate: Screen,
    alt_active: bool,
    style: CellStyle,
    cursor_visible: bool,
    title: String,
    scroll_offset: usize,
    parse_state: ParseState,
    csi_buf: Vec<u8>,
    osc_buf: Vec<u8>,
    utf8_buf: Vec<u8>,
}

impl TerminalBuffer {
    pub fn new(cols: usize, rows: usize) -> Self {
        Self {
            primary: Screen::new(cols, rows, DEFAULT_SCROLLBACK_LIMIT),
            alternate: Screen::new(cols, rows, 0),
            alt_active: false,
            style: CellStyle::default(),
            cursor_visible: true,
            title: String::from("终端"),
            scroll_offset: 0,
            parse_state: ParseState::Normal,
            csi_buf: Vec::new(),
            osc_buf: Vec::new(),
            utf8_buf: Vec::new(),
        }
    }

    fn active_screen(&mut self) -> (&mut Screen, bool) {
        if self.alt_active {
            (&mut self.alternate, false)
        } else {
            (&mut self.primary, true)
        }
    }

    fn screen_ref(&self) -> &Screen {
        if self.alt_active {
            &self.alternate
        } else {
            &self.primary
        }
    }

    pub fn resize(&mut self, cols: usize, rows: usize) {
        self.primary.resize(cols, rows);
        self.alternate.resize(cols, rows);
        self.clamp_scroll();
    }

    pub fn scroll_by(&mut self, delta: isize) {
        let max_scroll = if self.alt_active {
            0
        } else {
            self.primary.scrollback.len()
        };
        let next = if delta >= 0 {
            self.scroll_offset.saturating_add(delta as usize)
        } else {
            self.scroll_offset.saturating_sub(delta.unsigned_abs())
        };
        self.scroll_offset = next.min(max_scroll);
    }

    pub fn scroll_to_bottom(&mut self) {
        self.scroll_offset = 0;
    }

    fn clamp_scroll(&mut self) {
        let max_scroll = if self.alt_active {
            0
        } else {
            self.primary.scrollback.len()
        };
        self.scroll_offset = self.scroll_offset.min(max_scroll);
    }

    pub fn feed_bytes(&mut self, data: &[u8]) {
        for &byte in data {
            match self.parse_state {
                ParseState::Normal => self.handle_normal_byte(byte),
                ParseState::Escape => self.handle_escape_byte(byte),
                ParseState::Csi => self.handle_csi_byte(byte),
                ParseState::Osc => self.handle_osc_byte(byte),
                ParseState::OscEsc => {
                    if byte == b'\\' {
                        self.finish_osc();
                        self.parse_state = ParseState::Normal;
                    } else {
                        self.osc_buf.push(0x1b);
                        self.osc_buf.push(byte);
                        self.parse_state = ParseState::Osc;
                    }
                }
                ParseState::Charset => {
                    self.parse_state = ParseState::Normal;
                }
            }
        }
        self.clamp_scroll();
    }

    fn handle_normal_byte(&mut self, byte: u8) {
        // Flush incomplete UTF-8 sequence if a control byte arrives.
        if byte < 0x80 && !self.utf8_buf.is_empty() {
            self.utf8_buf.clear();
        }
        match byte {
            0x1b => {
                self.parse_state = ParseState::Escape;
            }
            b'\r' => {
                let (scr, _) = self.active_screen();
                scr.cursor_col = 0;
                scr.pending_wrap = false;
            }
            b'\n' | 0x0b | 0x0c => {
                let (scr, save) = self.active_screen();
                scr.linefeed(save);
                if self.scroll_offset > 0 && save {
                    self.scroll_offset = self
                        .scroll_offset
                        .saturating_add(1)
                        .min(self.primary.scrollback.len());
                }
            }
            0x08 => {
                let (scr, _) = self.active_screen();
                scr.cursor_col = scr.cursor_col.saturating_sub(1);
                scr.pending_wrap = false;
            }
            b'\t' => {
                let (scr, _) = self.active_screen();
                let next_tab = ((scr.cursor_col / 8) + 1) * 8;
                scr.cursor_col = next_tab.min(scr.cols - 1);
                scr.pending_wrap = false;
            }
            0x07 | 0x00..=0x06 | 0x0e..=0x1a | 0x1c..=0x1f => {}
            0x20..=0x7e => {
                let style = self.style;
                let (scr, save) = self.active_screen();
                scr.put_char(byte as char, style, save);
            }
            0x7f => {}
            0x80..=0xff => {
                self.utf8_buf.push(byte);
                match std::str::from_utf8(&self.utf8_buf) {
                    Ok(s) => {
                        let chars: Vec<char> = s.chars().collect();
                        self.utf8_buf.clear();
                        let style = self.style;
                        let (scr, save) = self.active_screen();
                        for ch in chars {
                            scr.put_char(ch, style, save);
                        }
                    }
                    Err(err) => {
                        if err.error_len().is_some() || self.utf8_buf.len() >= 4 {
                            self.utf8_buf.clear();
                            let style = self.style;
                            let (scr, save) = self.active_screen();
                            scr.put_char('\u{FFFD}', style, save);
                        }
                    }
                }
            }
        }
    }

    fn handle_escape_byte(&mut self, byte: u8) {
        match byte {
            b'[' => {
                self.csi_buf.clear();
                self.parse_state = ParseState::Csi;
            }
            b']' => {
                self.osc_buf.clear();
                self.parse_state = ParseState::Osc;
            }
            b'(' | b')' | b'*' | b'+' => {
                self.parse_state = ParseState::Charset;
            }
            b'7' => {
                let (scr, _) = self.active_screen();
                scr.saved_row = scr.cursor_row;
                scr.saved_col = scr.cursor_col;
                self.parse_state = ParseState::Normal;
            }
            b'8' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = scr.saved_row;
                scr.cursor_col = scr.saved_col;
                scr.clamp_cursor();
                scr.pending_wrap = false;
                self.parse_state = ParseState::Normal;
            }
            b'M' => {
                let (scr, _) = self.active_screen();
                scr.reverse_index();
                self.parse_state = ParseState::Normal;
            }
            b'D' => {
                let (scr, save) = self.active_screen();
                scr.linefeed(save);
                self.parse_state = ParseState::Normal;
            }
            b'E' => {
                let (scr, save) = self.active_screen();
                scr.cursor_col = 0;
                scr.linefeed(save);
                self.parse_state = ParseState::Normal;
            }
            b'c' => {
                let cols = self.primary.cols;
                let rows = self.primary.rows;
                *self = Self::new(cols, rows);
            }
            _ => {
                self.parse_state = ParseState::Normal;
            }
        }
    }

    fn handle_csi_byte(&mut self, byte: u8) {
        if (0x40..=0x7e).contains(&byte) {
            let raw = std::mem::take(&mut self.csi_buf);
            self.dispatch_csi(&raw, byte);
            self.parse_state = ParseState::Normal;
        } else if self.csi_buf.len() < 128 {
            self.csi_buf.push(byte);
        }
    }

    fn handle_osc_byte(&mut self, byte: u8) {
        if byte == 0x07 {
            self.finish_osc();
            self.parse_state = ParseState::Normal;
        } else if byte == 0x1b {
            self.parse_state = ParseState::OscEsc;
        } else if self.osc_buf.len() < 512 {
            self.osc_buf.push(byte);
        }
    }

    fn finish_osc(&mut self) {
        let raw = std::mem::take(&mut self.osc_buf);
        let text = String::from_utf8_lossy(&raw);
        if let Some((code, payload)) = text.split_once(';')
            && (code == "0" || code == "2")
        {
            let cleaned = payload.trim();
            if !cleaned.is_empty() {
                self.title = cleaned.to_string();
            }
        }
    }

    fn parse_csi_params(raw: &[u8]) -> (bool, Vec<u16>) {
        let private = raw.first() == Some(&b'?');
        let slice = if private { &raw[1..] } else { raw };
        let s = std::str::from_utf8(slice).unwrap_or("");
        let mut params = Vec::new();
        if s.is_empty() {
            return (private, params);
        }
        for part in s.split(';') {
            let trimmed = part.split(':').next().unwrap_or("");
            let val = trimmed.parse::<u16>().unwrap_or(0);
            params.push(val);
        }
        (private, params)
    }

    fn dispatch_csi(&mut self, raw: &[u8], final_byte: u8) {
        let (private, params) = Self::parse_csi_params(raw);
        let p0 = params.first().copied().unwrap_or(0);
        let p1 = params.get(1).copied().unwrap_or(0);
        let p0_nz = if p0 == 0 { 1 } else { p0 as usize };

        if private {
            match final_byte {
                b'h' => {
                    for &p in &params {
                        match p {
                            25 => self.cursor_visible = true,
                            47 | 1047 | 1049 if !self.alt_active => {
                                if p == 1049 {
                                    self.primary.saved_row = self.primary.cursor_row;
                                    self.primary.saved_col = self.primary.cursor_col;
                                }
                                self.alternate =
                                    Screen::new(self.primary.cols, self.primary.rows, 0);
                                self.alt_active = true;
                                self.scroll_offset = 0;
                            }
                            _ => {}
                        }
                    }
                }
                b'l' => {
                    for &p in &params {
                        match p {
                            25 => self.cursor_visible = false,
                            47 | 1047 | 1049 if self.alt_active => {
                                self.alt_active = false;
                                if p == 1049 {
                                    self.primary.cursor_row = self.primary.saved_row;
                                    self.primary.cursor_col = self.primary.saved_col;
                                    self.primary.clamp_cursor();
                                }
                                self.scroll_offset = 0;
                            }
                            _ => {}
                        }
                    }
                }
                _ => {}
            }
            return;
        }

        let style = self.style;
        match final_byte {
            b'A' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = scr.cursor_row.saturating_sub(p0_nz);
                scr.pending_wrap = false;
            }
            b'B' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = (scr.cursor_row + p0_nz).min(scr.rows - 1);
                scr.pending_wrap = false;
            }
            b'C' => {
                let (scr, _) = self.active_screen();
                scr.cursor_col = (scr.cursor_col + p0_nz).min(scr.cols - 1);
                scr.pending_wrap = false;
            }
            b'D' => {
                let (scr, _) = self.active_screen();
                scr.cursor_col = scr.cursor_col.saturating_sub(p0_nz);
                scr.pending_wrap = false;
            }
            b'E' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = (scr.cursor_row + p0_nz).min(scr.rows - 1);
                scr.cursor_col = 0;
                scr.pending_wrap = false;
            }
            b'F' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = scr.cursor_row.saturating_sub(p0_nz);
                scr.cursor_col = 0;
                scr.pending_wrap = false;
            }
            b'G' => {
                let (scr, _) = self.active_screen();
                scr.cursor_col = p0_nz.saturating_sub(1).min(scr.cols - 1);
                scr.pending_wrap = false;
            }
            b'H' | b'f' => {
                let (scr, _) = self.active_screen();
                let r = if p0 == 0 { 0 } else { (p0 as usize) - 1 };
                let c = if p1 == 0 { 0 } else { (p1 as usize) - 1 };
                scr.cursor_row = r.min(scr.rows - 1);
                scr.cursor_col = c.min(scr.cols - 1);
                scr.pending_wrap = false;
            }
            b'd' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = p0_nz.saturating_sub(1).min(scr.rows - 1);
                scr.pending_wrap = false;
            }
            b'J' => {
                let (scr, _) = self.active_screen();
                scr.erase_in_display(p0, style);
                scr.pending_wrap = false;
            }
            b'K' => {
                let (scr, _) = self.active_screen();
                scr.erase_in_line(p0, style);
                scr.pending_wrap = false;
            }
            b'S' => {
                let (scr, save) = self.active_screen();
                scr.scroll_up_region(p0_nz, save);
            }
            b'T' => {
                let (scr, _) = self.active_screen();
                scr.scroll_down_region(p0_nz);
            }
            b'L' => {
                let (scr, _) = self.active_screen();
                let r = scr.cursor_row;
                let bottom = scr.scroll_bottom.min(scr.rows - 1);
                if r <= bottom {
                    for _ in 0..p0_nz {
                        scr.grid.remove(bottom);
                        scr.grid.insert(r, Screen::blank_row(scr.cols));
                    }
                }
            }
            b'M' => {
                let (scr, _) = self.active_screen();
                let r = scr.cursor_row;
                let bottom = scr.scroll_bottom.min(scr.rows - 1);
                if r <= bottom {
                    for _ in 0..p0_nz {
                        scr.grid.remove(r);
                        scr.grid.insert(bottom, Screen::blank_row(scr.cols));
                    }
                }
            }
            b'P' => {
                let (scr, _) = self.active_screen();
                let r = scr.cursor_row;
                let c = scr.cursor_col;
                let n = p0_nz.min(scr.cols - c);
                scr.grid[r].drain(c..c + n);
                for _ in 0..n {
                    scr.grid[r].push(Cell {
                        ch: ' ',
                        width: 1,
                        style,
                    });
                }
            }
            b'@' => {
                let (scr, _) = self.active_screen();
                let r = scr.cursor_row;
                let c = scr.cursor_col;
                let n = p0_nz.min(scr.cols - c);
                for _ in 0..n {
                    scr.grid[r].insert(
                        c,
                        Cell {
                            ch: ' ',
                            width: 1,
                            style,
                        },
                    );
                    scr.grid[r].pop();
                }
            }
            b'X' => {
                let (scr, _) = self.active_screen();
                let r = scr.cursor_row;
                let end = (scr.cursor_col + p0_nz).min(scr.cols);
                for c in scr.cursor_col..end {
                    scr.grid[r][c] = Cell {
                        ch: ' ',
                        width: 1,
                        style,
                    };
                }
            }
            b'r' => {
                let (scr, _) = self.active_screen();
                let top = if p0 == 0 { 0 } else { (p0 as usize) - 1 };
                let bottom = if p1 == 0 {
                    scr.rows - 1
                } else {
                    (p1 as usize) - 1
                };
                if top < bottom && bottom < scr.rows {
                    scr.scroll_top = top;
                    scr.scroll_bottom = bottom;
                } else {
                    scr.scroll_top = 0;
                    scr.scroll_bottom = scr.rows - 1;
                }
                scr.cursor_row = 0;
                scr.cursor_col = 0;
                scr.pending_wrap = false;
            }
            b's' => {
                let (scr, _) = self.active_screen();
                scr.saved_row = scr.cursor_row;
                scr.saved_col = scr.cursor_col;
            }
            b'u' => {
                let (scr, _) = self.active_screen();
                scr.cursor_row = scr.saved_row;
                scr.cursor_col = scr.saved_col;
                scr.clamp_cursor();
                scr.pending_wrap = false;
            }
            b'm' => self.apply_sgr(&params),
            _ => {}
        }
    }

    fn apply_sgr(&mut self, params: &[u16]) {
        if params.is_empty() {
            self.style = CellStyle::default();
            return;
        }
        let mut i = 0;
        while i < params.len() {
            let p = params[i];
            match p {
                0 => self.style = CellStyle::default(),
                1 => self.style.bold = true,
                2 => self.style.dim = true,
                3 => self.style.italic = true,
                4 => self.style.underline = true,
                7 => self.style.inverse = true,
                22 => {
                    self.style.bold = false;
                    self.style.dim = false;
                }
                23 => self.style.italic = false,
                24 => self.style.underline = false,
                27 => self.style.inverse = false,
                30..=37 => self.style.fg = (p - 30 + 1) as u32,
                39 => self.style.fg = 0,
                40..=47 => self.style.bg = (p - 40 + 1) as u32,
                49 => self.style.bg = 0,
                90..=97 => self.style.fg = (p - 90 + 9) as u32,
                100..=107 => self.style.bg = (p - 100 + 9) as u32,
                38 | 48 => {
                    let is_fg = p == 38;
                    if let Some(&mode) = params.get(i + 1) {
                        if mode == 5
                            && let Some(&idx) = params.get(i + 2)
                        {
                            let encoded = (idx as u32).min(255) + 17;
                            if is_fg {
                                self.style.fg = encoded;
                            } else {
                                self.style.bg = encoded;
                            }
                            i += 2;
                        } else if mode == 2
                            && let (Some(&r), Some(&g), Some(&b)) =
                                (params.get(i + 2), params.get(i + 3), params.get(i + 4))
                        {
                            let rgb = 0x0100_0000
                                | (((r as u32).min(255)) << 16)
                                | (((g as u32).min(255)) << 8)
                                | ((b as u32).min(255));
                            if is_fg {
                                self.style.fg = rgb;
                            } else {
                                self.style.bg = rgb;
                            }
                            i += 4;
                        }
                    }
                }
                _ => {}
            }
            i += 1;
        }
    }

    pub fn snapshot(&self) -> TerminalSnapshot {
        let scr = self.screen_ref();
        let max_scroll = if self.alt_active {
            0
        } else {
            scr.scrollback.len()
        };
        let offset = self.scroll_offset.min(max_scroll);

        // Combine scrollback tail + active grid view window of height `scr.rows`.
        let total = scr.scrollback.len() + scr.rows;
        let end = total.saturating_sub(offset);
        let start = end.saturating_sub(scr.rows);

        let mut lines = Vec::with_capacity(scr.rows);
        let mut plain_lines = Vec::with_capacity(scr.rows);

        for abs_idx in start..end {
            let row = if abs_idx < scr.scrollback.len() {
                &scr.scrollback[abs_idx]
            } else {
                &scr.grid[abs_idx - scr.scrollback.len()]
            };

            let mut spans: Vec<RenderSpan> = Vec::new();
            let mut plain = String::new();
            let mut cur_style: Option<CellStyle> = None;
            let mut cur_text = String::new();

            for cell in row {
                if cell.width == 0 {
                    continue;
                }
                let ch = cell.ch;
                plain.push(ch);
                if cur_style == Some(cell.style) {
                    cur_text.push(ch);
                } else {
                    if let Some(st) = cur_style
                        && !cur_text.is_empty()
                    {
                        spans.push(RenderSpan {
                            text: std::mem::take(&mut cur_text),
                            fg: st.fg,
                            bg: st.bg,
                            bold: st.bold,
                            dim: st.dim,
                            italic: st.italic,
                            underline: st.underline,
                            inverse: st.inverse,
                        });
                    }
                    cur_style = Some(cell.style);
                    cur_text.push(ch);
                }
            }
            if let Some(st) = cur_style
                && !cur_text.is_empty()
            {
                spans.push(RenderSpan {
                    text: cur_text,
                    fg: st.fg,
                    bg: st.bg,
                    bold: st.bold,
                    dim: st.dim,
                    italic: st.italic,
                    underline: st.underline,
                    inverse: st.inverse,
                });
            }
            // Trim trailing plain whitespace while keeping styled background blocks intact.
            plain_lines.push(plain.trim_end().to_string());
            lines.push(spans);
        }

        let cursor_row = if offset == 0 {
            scr.cursor_row
        } else {
            scr.rows
        };

        TerminalSnapshot {
            cols: scr.cols,
            rows: scr.rows,
            cursor_row,
            cursor_col: scr.cursor_col,
            cursor_visible: self.cursor_visible && offset == 0,
            title: self.title.clone(),
            scroll_offset: offset,
            max_scroll,
            alt_screen: self.alt_active,
            lines,
            plain_lines,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_split_utf8_cjk_and_wide_width() {
        let mut buf = TerminalBuffer::new(40, 8);
        let text = "中文终端测试 hello".as_bytes();
        // Feed byte-by-byte to stress streaming UTF-8 decoding.
        for &b in text {
            buf.feed_bytes(&[b]);
        }
        let snap = buf.snapshot();
        assert_eq!(snap.plain_lines[0], "中文终端测试 hello");
        // 6 CJK chars (12 cols) + 1 space + 5 ascii = 18 cols
        assert_eq!(snap.cursor_col, 18);
    }

    #[test]
    fn parses_sgr_colors_and_styles() {
        let mut buf = TerminalBuffer::new(40, 6);
        buf.feed_bytes(b"\x1b[1;32mOK\x1b[0m \x1b[38;5;208mWARN\x1b[0m");
        let snap = buf.snapshot();
        assert_eq!(snap.plain_lines[0], "OK WARN");
        assert_eq!(snap.lines[0][0].text, "OK");
        assert!(snap.lines[0][0].bold);
        assert_eq!(snap.lines[0][0].fg, 3); // green = 32 -> 3
        assert_eq!(snap.lines[0][2].text, "WARN");
        assert_eq!(snap.lines[0][2].fg, 208 + 17);
    }

    #[test]
    fn supports_clear_cursor_move_and_scrollback() {
        let mut buf = TerminalBuffer::new(20, 4);
        for i in 1..=8 {
            buf.feed_bytes(format!("line{i}\r\n").as_bytes());
        }
        let bottom = buf.snapshot();
        assert_eq!(bottom.plain_lines[0], "line6");
        assert!(bottom.max_scroll >= 4);

        buf.scroll_by(4);
        let top = buf.snapshot();
        assert_eq!(top.scroll_offset, 4);
        assert_eq!(top.plain_lines[0], "line2");

        buf.scroll_to_bottom();
        buf.feed_bytes(b"\x1b[2J\x1b[Hready");
        let cleared = buf.snapshot();
        assert_eq!(cleared.plain_lines[0], "ready");
        assert_eq!(cleared.cursor_row, 0);
        assert_eq!(cleared.cursor_col, 5);
    }

    #[test]
    fn updates_osc_title_and_alt_screen() {
        let mut buf = TerminalBuffer::new(20, 4);
        buf.feed_bytes(b"main\x1b]0;pacman-ui\x07\x1b[?1049h\x1b[Halt");
        let alt = buf.snapshot();
        assert!(alt.alt_screen);
        assert_eq!(alt.title, "pacman-ui");
        assert_eq!(alt.plain_lines[0], "alt");

        buf.feed_bytes(b"\x1b[?1049l");
        let restored = buf.snapshot();
        assert!(!restored.alt_screen);
        assert_eq!(restored.plain_lines[0], "main");
    }
}
