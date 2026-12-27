use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::io::{self, Read};
use std::net::Ipv4Addr;
use std::path::Path;

/// NetworkManager device types used for high-confidence classification.
pub const NM_DEVICE_TYPE_ETHERNET: u32 = 1;
pub const NM_DEVICE_TYPE_WIFI: u32 = 2;

/// NetworkManager device states.
pub const NM_DEVICE_STATE_UNAVAILABLE: u32 = 20;
pub const NM_DEVICE_STATE_DISCONNECTED: u32 = 30;
pub const NM_DEVICE_STATE_PREPARE: u32 = 40;
pub const NM_DEVICE_STATE_IP_CONFIG: u32 = 70;
pub const NM_DEVICE_STATE_IP_CHECK: u32 = 80;
pub const NM_DEVICE_STATE_ACTIVATED: u32 = 100;

/// NetworkManager global connectivity values.
pub const NM_CONNECTIVITY_UNKNOWN: u32 = 0;
pub const NM_CONNECTIVITY_NONE: u32 = 1;
pub const NM_CONNECTIVITY_PORTAL: u32 = 2;
pub const NM_CONNECTIVITY_LIMITED: u32 = 3;
pub const NM_CONNECTIVITY_FULL: u32 = 4;

const ARPHRD_ETHER: u32 = 1;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum InterfaceKind {
    Wired,
    Wireless,
    Loopback,
    Virtual,
    Other,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PrimaryType {
    Wired,
    Wireless,
    None,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PrimaryState {
    Connected,
    Limited,
    Disconnected,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum WiredState {
    Connected,
    Limited,
    Unplugged,
    Unavailable,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum WirelessState {
    Connected,
    Limited,
    Disconnected,
    Off,
    Unavailable,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct DefaultRoute {
    pub interface: String,
    pub gateway: Option<String>,
    pub metric: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct InterfaceInput {
    pub name: String,
    #[serde(default)]
    pub arphrd_type: Option<u32>,
    #[serde(default)]
    pub has_wireless_dir: bool,
    #[serde(default)]
    pub is_virtual_sysfs: bool,
    #[serde(default)]
    pub nm_device_type: Option<u32>,
    #[serde(default)]
    pub nm_state: Option<u32>,
    #[serde(default)]
    pub nm_connection_name: Option<String>,
    #[serde(default)]
    pub carrier: Option<bool>,
    #[serde(default)]
    pub operstate: String,
    #[serde(default)]
    pub ipv4: Option<String>,
    #[serde(default)]
    pub mac: Option<String>,
    #[serde(default)]
    pub speed_mbps: Option<i32>,
    #[serde(default)]
    pub duplex: Option<String>,
    #[serde(default)]
    pub ssid: Option<String>,
    #[serde(default)]
    pub signal_strength: Option<u8>,
    #[serde(default)]
    pub gateway: Option<String>,
    #[serde(default)]
    pub dns: Vec<String>,
    #[serde(default)]
    pub has_default_route: bool,
    #[serde(default)]
    pub route_metric: Option<u32>,
    #[serde(default)]
    pub internet_reachable: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WiredSummary {
    pub available: bool,
    pub state: WiredState,
    pub interface: String,
    pub connection_name: String,
    pub ip: String,
    pub mac: String,
    pub gateway: String,
    pub dns: Vec<String>,
    pub carrier: bool,
    pub operstate: String,
    pub speed_mbps: i32,
    pub duplex: String,
    pub has_default_route: bool,
    pub route_metric: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WirelessSummary {
    pub available: bool,
    pub enabled: bool,
    pub state: WirelessState,
    pub interface: String,
    pub connection_name: String,
    pub ssid: String,
    pub signal_strength: u8,
    pub ip: String,
    pub mac: String,
    pub gateway: String,
    pub dns: Vec<String>,
    pub operstate: String,
    pub has_default_route: bool,
    pub route_metric: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct NetworkSnapshot {
    pub primary_type: PrimaryType,
    pub primary_state: PrimaryState,
    pub wired_state: WiredState,
    pub wireless_state: WirelessState,
    pub interface: String,
    pub connection_name: String,
    pub ssid: String,
    pub signal_strength: u8,
    pub ip: String,
    pub mac: String,
    pub gateway: String,
    pub dns: Vec<String>,
    pub has_wired: bool,
    pub has_wireless: bool,
    pub wireless_enabled: bool,
    pub dual_connected: bool,
    pub source: String,
    pub wired: WiredSummary,
    pub wireless: WirelessSummary,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ClassifyRequest {
    #[serde(default)]
    pub interfaces: Vec<InterfaceInput>,
    #[serde(default)]
    pub wireless_enabled: Option<bool>,
    #[serde(default)]
    pub nm_primary_device: Option<String>,
    #[serde(default)]
    pub nm_primary_type: Option<String>,
    #[serde(default)]
    pub nm_connectivity: Option<u32>,
    #[serde(default)]
    pub source: Option<String>,
    #[serde(default)]
    pub system_dns: Vec<String>,
    #[serde(default)]
    pub default_routes: Vec<DefaultRoute>,
}

/// Filters loopback, container, bridge, tunnel and VM virtual interfaces so
/// they are never mistaken for a physical Ethernet or Wi-Fi connection.
pub fn is_virtual_interface_name(name: &str) -> bool {
    let lower = name.trim().to_ascii_lowercase();
    if lower.is_empty() || lower == "lo" {
        return true;
    }
    const VIRTUAL_PREFIXES: &[&str] = &[
        "docker",
        "veth",
        "virbr",
        "br-",
        "tun",
        "tap",
        "lxc",
        "cni",
        "flannel",
        "wg",
        "tailscale",
        "vmnet",
        "vboxnet",
        "ppp",
        "sit",
        "ip6tnl",
        "ip6gre",
        "gre",
        "dummy",
        "bond",
        "team",
        "macvtap",
        "ifb",
        "zt",
    ];
    VIRTUAL_PREFIXES.iter().any(|p| lower.starts_with(p))
}

/// Classifies a single interface using NetworkManager type first, then sysfs
/// hardware attributes (`wireless/` / `phy80211` / `ARPHRD_ETHER`), never
/// relying on interface name prefixes like `eth0` or `wlan0`.
pub fn classify_interface(input: &InterfaceInput) -> InterfaceKind {
    let name = input.name.trim();
    if name.eq_ignore_ascii_case("lo") || input.arphrd_type == Some(772) {
        return InterfaceKind::Loopback;
    }

    // 1. NetworkManager real device type takes highest priority.
    if let Some(nm_type) = input.nm_device_type {
        return match nm_type {
            NM_DEVICE_TYPE_WIFI => InterfaceKind::Wireless,
            NM_DEVICE_TYPE_ETHERNET => {
                if input.is_virtual_sysfs || is_virtual_interface_name(name) {
                    InterfaceKind::Virtual
                } else {
                    InterfaceKind::Wired
                }
            }
            _ => InterfaceKind::Virtual,
        };
    }

    // 2. Sysfs virtual filtering before Ethernet fallback.
    if input.is_virtual_sysfs || is_virtual_interface_name(name) {
        return InterfaceKind::Virtual;
    }

    // 3. Sysfs wireless marker (`wireless/` or `phy80211`).
    if input.has_wireless_dir {
        return InterfaceKind::Wireless;
    }

    // 4. Sysfs Ethernet (`type == 1`, ARPHRD_ETHER) and non-wireless.
    if input.arphrd_type == Some(ARPHRD_ETHER) {
        return InterfaceKind::Wired;
    }

    InterfaceKind::Other
}

fn non_empty_ip(ip: Option<&str>) -> Option<&str> {
    let s = ip?.trim();
    if s.is_empty() || s == "--" {
        None
    } else {
        Some(s)
    }
}

fn parse_proc_route_hex_ip(hex: &str) -> Option<String> {
    if hex.len() != 8 {
        return None;
    }
    let val = u32::from_str_radix(hex, 16).ok()?;
    if val == 0 {
        return None;
    }
    // /proc/net/route stores IPv4 in host byte order (little-endian on x86/arm).
    let octets = val.to_ne_bytes();
    Some(Ipv4Addr::new(octets[0], octets[1], octets[2], octets[3]).to_string())
}

pub fn parse_default_routes(proc_net_route: &str) -> Vec<DefaultRoute> {
    let mut routes = Vec::new();
    for line in proc_net_route.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 8 {
            continue;
        }
        let iface = cols[0];
        let dest = cols[1];
        if dest != "00000000" {
            continue;
        }
        let flags = u32::from_str_radix(cols[3], 16).unwrap_or(0);
        // RTF_UP (0x1) must be set.
        if (flags & 0x1) == 0 {
            continue;
        }
        let gateway = parse_proc_route_hex_ip(cols[2]);
        let metric = cols[6].parse::<u32>().unwrap_or(u32::MAX);
        routes.push(DefaultRoute {
            interface: iface.to_string(),
            gateway,
            metric,
        });
    }
    routes.sort_by_key(|r| (r.metric, r.interface.clone()));
    routes
}

pub fn parse_resolv_conf(raw: &str) -> Vec<String> {
    let mut servers = Vec::new();
    for line in raw.lines() {
        let trimmed = line.split('#').next().unwrap_or("").trim();
        let mut parts = trimmed.split_whitespace();
        if parts.next() == Some("nameserver")
            && let Some(addr) = parts.next()
            && !servers.iter().any(|s| s == addr)
        {
            servers.push(addr.to_string());
        }
    }
    servers
}

fn is_link_up(input: &InterfaceInput) -> bool {
    if let Some(carrier) = input.carrier {
        return carrier;
    }
    if let Some(nm_state) = input.nm_state {
        if nm_state >= NM_DEVICE_STATE_PREPARE {
            return true;
        }
        if nm_state <= NM_DEVICE_STATE_DISCONNECTED {
            return false;
        }
    }
    matches!(
        input.operstate.trim().to_ascii_lowercase().as_str(),
        "up" | "dormant" | "unknown"
    ) && input.operstate.trim() != ""
}

fn evaluate_wired_state(
    input: &InterfaceInput,
    nm_connectivity: Option<u32>,
    is_primary_candidate: bool,
) -> WiredState {
    if input.nm_state == Some(NM_DEVICE_STATE_UNAVAILABLE) && input.carrier != Some(true) {
        return WiredState::Unplugged;
    }
    let has_ip = non_empty_ip(input.ipv4.as_deref()).is_some();
    let link_up = is_link_up(input);
    let nm_active = input
        .nm_state
        .is_some_and(|s| s >= NM_DEVICE_STATE_IP_CONFIG);

    if !link_up && !nm_active && !has_ip {
        return WiredState::Unplugged;
    }

    // Physical carrier is present (or NM says active) but no IPv4 yet -> limited.
    if !has_ip {
        return WiredState::Limited;
    }

    if input.internet_reachable == Some(false) {
        return WiredState::Limited;
    }

    if is_primary_candidate
        && let Some(conn) = nm_connectivity
        && matches!(
            conn,
            NM_CONNECTIVITY_NONE | NM_CONNECTIVITY_PORTAL | NM_CONNECTIVITY_LIMITED
        )
    {
        return WiredState::Limited;
    }

    if let Some(nm_state) = input.nm_state
        && nm_state < NM_DEVICE_STATE_ACTIVATED
    {
        return WiredState::Limited;
    }

    WiredState::Connected
}

fn evaluate_wireless_state(
    input: &InterfaceInput,
    wireless_enabled: bool,
    nm_connectivity: Option<u32>,
    is_primary_candidate: bool,
) -> WirelessState {
    if !wireless_enabled {
        return WirelessState::Off;
    }

    let has_ip = non_empty_ip(input.ipv4.as_deref()).is_some();
    let has_ssid = input.ssid.as_deref().is_some_and(|s| !s.trim().is_empty());
    let oper_up = input.operstate.trim().eq_ignore_ascii_case("up");
    let carrier_up = input.carrier == Some(true);
    let nm_state = input.nm_state;

    let nm_connected = nm_state.is_some_and(|s| s >= NM_DEVICE_STATE_ACTIVATED);
    let nm_connecting_or_limited = nm_state
        .is_some_and(|s| (NM_DEVICE_STATE_IP_CONFIG..NM_DEVICE_STATE_ACTIVATED).contains(&s));

    if nm_state == Some(NM_DEVICE_STATE_UNAVAILABLE) {
        return WirelessState::Off;
    }

    let associated = nm_connected || nm_connecting_or_limited || (has_ssid && (oper_up || carrier_up)) || (oper_up && has_ip);
    if !associated {
        return WirelessState::Disconnected;
    }

    if !has_ip || nm_connecting_or_limited || input.internet_reachable == Some(false) {
        return WirelessState::Limited;
    }

    if is_primary_candidate
        && let Some(conn) = nm_connectivity
        && matches!(
            conn,
            NM_CONNECTIVITY_NONE | NM_CONNECTIVITY_PORTAL | NM_CONNECTIVITY_LIMITED
        )
    {
        return WirelessState::Limited;
    }

    WirelessState::Connected
}

fn wired_rank(input: &InterfaceInput) -> (u8, u8, u8, u8, u32, String) {
    let has_route = if input.has_default_route { 0 } else { 1 };
    let has_ip = if non_empty_ip(input.ipv4.as_deref()).is_some() {
        0
    } else {
        1
    };
    let nm_act = if input.nm_state == Some(NM_DEVICE_STATE_ACTIVATED) {
        0
    } else {
        1
    };
    let carrier = if is_link_up(input) { 0 } else { 1 };
    let metric = input.route_metric.unwrap_or(u32::MAX);
    (has_route, has_ip, nm_act, carrier, metric, input.name.clone())
}

fn wireless_rank(input: &InterfaceInput) -> (u8, u8, u8, u8, u32, String) {
    let has_route = if input.has_default_route { 0 } else { 1 };
    let nm_act = if input.nm_state == Some(NM_DEVICE_STATE_ACTIVATED) {
        0
    } else {
        1
    };
    let has_ip = if non_empty_ip(input.ipv4.as_deref()).is_some() {
        0
    } else {
        1
    };
    let oper = if input.operstate.trim().eq_ignore_ascii_case("up") || input.carrier == Some(true) {
        0
    } else {
        1
    };
    let metric = input.route_metric.unwrap_or(u32::MAX);
    (has_route, nm_act, has_ip, oper, metric, input.name.clone())
}

fn build_wired_summary(
    input: Option<&InterfaceInput>,
    state: WiredState,
    system_dns: &[String],
) -> WiredSummary {
    match input {
        Some(i) => WiredSummary {
            available: true,
            state,
            interface: i.name.clone(),
            connection_name: i.nm_connection_name.clone().unwrap_or_default(),
            ip: non_empty_ip(i.ipv4.as_deref()).unwrap_or("").to_string(),
            mac: i.mac.clone().unwrap_or_default(),
            gateway: non_empty_ip(i.gateway.as_deref()).unwrap_or("").to_string(),
            dns: if i.dns.is_empty() && state != WiredState::Unplugged {
                system_dns.to_vec()
            } else {
                i.dns.clone()
            },
            carrier: is_link_up(i),
            operstate: i.operstate.clone(),
            speed_mbps: i.speed_mbps.filter(|&s| s > 0).unwrap_or(0),
            duplex: i.duplex.clone().unwrap_or_default(),
            has_default_route: i.has_default_route,
            route_metric: i.route_metric,
        },
        None => WiredSummary {
            available: false,
            state: WiredState::Unavailable,
            interface: String::new(),
            connection_name: String::new(),
            ip: String::new(),
            mac: String::new(),
            gateway: String::new(),
            dns: Vec::new(),
            carrier: false,
            operstate: String::new(),
            speed_mbps: 0,
            duplex: String::new(),
            has_default_route: false,
            route_metric: None,
        },
    }
}

fn build_wireless_summary(
    input: Option<&InterfaceInput>,
    enabled: bool,
    state: WirelessState,
    system_dns: &[String],
) -> WirelessSummary {
    match input {
        Some(i) => {
            let ssid = if matches!(state, WirelessState::Connected | WirelessState::Limited) {
                i.ssid.clone().unwrap_or_default()
            } else {
                String::new()
            };
            let signal = if matches!(state, WirelessState::Connected | WirelessState::Limited) {
                i.signal_strength.unwrap_or(0).min(100)
            } else {
                0
            };
            WirelessSummary {
                available: true,
                enabled,
                state,
                interface: i.name.clone(),
                connection_name: if matches!(state, WirelessState::Connected | WirelessState::Limited)
                {
                    i.nm_connection_name.clone().unwrap_or_else(|| ssid.clone())
                } else {
                    String::new()
                },
                ssid,
                signal_strength: signal,
                ip: if matches!(state, WirelessState::Connected | WirelessState::Limited) {
                    non_empty_ip(i.ipv4.as_deref()).unwrap_or("").to_string()
                } else {
                    String::new()
                },
                mac: i.mac.clone().unwrap_or_default(),
                gateway: if matches!(state, WirelessState::Connected | WirelessState::Limited) {
                    non_empty_ip(i.gateway.as_deref()).unwrap_or("").to_string()
                } else {
                    String::new()
                },
                dns: if i.dns.is_empty()
                    && matches!(state, WirelessState::Connected | WirelessState::Limited)
                {
                    system_dns.to_vec()
                } else {
                    i.dns.clone()
                },
                operstate: i.operstate.clone(),
                has_default_route: i.has_default_route,
                route_metric: i.route_metric,
            }
        }
        None => WirelessSummary {
            available: false,
            enabled: false,
            state: WirelessState::Unavailable,
            interface: String::new(),
            connection_name: String::new(),
            ssid: String::new(),
            signal_strength: 0,
            ip: String::new(),
            mac: String::new(),
            gateway: String::new(),
            dns: Vec::new(),
            operstate: String::new(),
            has_default_route: false,
            route_metric: None,
        },
    }
}

pub fn classify_network_snapshot(req: &ClassifyRequest) -> NetworkSnapshot {
    // Merge default route information when supplied separately.
    let mut route_by_iface: HashMap<&str, &DefaultRoute> = HashMap::new();
    for r in &req.default_routes {
        let entry = route_by_iface.entry(r.interface.as_str()).or_insert(r);
        if r.metric < entry.metric {
            *entry = r;
        }
    }

    let mut wired_ifaces: Vec<InterfaceInput> = Vec::new();
    let mut wireless_ifaces: Vec<InterfaceInput> = Vec::new();

    for raw in &req.interfaces {
        let mut item = raw.clone();
        if let Some(r) = route_by_iface.get(item.name.as_str()) {
            item.has_default_route = true;
            if item.route_metric.is_none() {
                item.route_metric = Some(r.metric);
            }
            if non_empty_ip(item.gateway.as_deref()).is_none() {
                item.gateway = r.gateway.clone();
            }
        }
        match classify_interface(&item) {
            InterfaceKind::Wired => wired_ifaces.push(item),
            InterfaceKind::Wireless => wireless_ifaces.push(item),
            InterfaceKind::Loopback | InterfaceKind::Virtual | InterfaceKind::Other => {}
        }
    }

    wired_ifaces.sort_by_key(wired_rank);
    wireless_ifaces.sort_by_key(wireless_rank);

    let best_wired = wired_ifaces.first();
    let best_wireless = wireless_ifaces.first();

    let has_wired = best_wired.is_some();
    let has_wireless = best_wireless.is_some();
    let wireless_enabled = if has_wireless {
        req.wireless_enabled.unwrap_or_else(|| {
            best_wireless
                .and_then(|w| w.nm_state)
                .map(|s| s != NM_DEVICE_STATE_UNAVAILABLE)
                .unwrap_or(true)
        })
    } else {
        false
    };

    // Determine which physical interface is preferred for NM global connectivity checks.
    let wired_has_ip = best_wired.is_some_and(|w| non_empty_ip(w.ipv4.as_deref()).is_some());
    let wireless_has_ip = best_wireless.is_some_and(|w| non_empty_ip(w.ipv4.as_deref()).is_some());
    let wired_has_route = best_wired.is_some_and(|w| w.has_default_route);
    let wireless_has_route = best_wireless.is_some_and(|w| w.has_default_route);

    let wired_metric = best_wired.and_then(|w| w.route_metric).unwrap_or(u32::MAX);
    let wireless_metric = best_wireless
        .and_then(|w| w.route_metric)
        .unwrap_or(u32::MAX);

    let nm_primary_dev = req
        .nm_primary_device
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let nm_primary_is_wired = nm_primary_dev
        .is_some_and(|d| best_wired.is_some_and(|w| w.name == d));
    let nm_primary_is_wireless = nm_primary_dev
        .is_some_and(|d| best_wireless.is_some_and(|w| w.name == d));

    let provisional_primary = if nm_primary_is_wired {
        PrimaryType::Wired
    } else if nm_primary_is_wireless {
        PrimaryType::Wireless
    } else if wired_has_route && wireless_has_route {
        if wired_metric <= wireless_metric {
            PrimaryType::Wired
        } else {
            PrimaryType::Wireless
        }
    } else if wired_has_route && wired_has_ip {
        PrimaryType::Wired
    } else if wireless_has_route && wireless_has_ip && wireless_enabled {
        PrimaryType::Wireless
    } else if wired_has_ip {
        PrimaryType::Wired
    } else if wireless_has_ip && wireless_enabled {
        PrimaryType::Wireless
    } else {
        PrimaryType::None
    };

    let wired_state = match best_wired {
        Some(w) => evaluate_wired_state(
            w,
            req.nm_connectivity,
            provisional_primary == PrimaryType::Wired,
        ),
        None => WiredState::Unavailable,
    };

    let wireless_state = match best_wireless {
        Some(w) => evaluate_wireless_state(
            w,
            wireless_enabled,
            req.nm_connectivity,
            provisional_primary == PrimaryType::Wireless,
        ),
        None => WirelessState::Unavailable,
    };

    let wired_summary = build_wired_summary(best_wired, wired_state, &req.system_dns);
    let wireless_summary =
        build_wireless_summary(best_wireless, wireless_enabled, wireless_state, &req.system_dns);

    let wired_online = matches!(wired_state, WiredState::Connected);
    let wireless_online = matches!(wireless_state, WirelessState::Connected);
    let wired_linked = matches!(wired_state, WiredState::Connected | WiredState::Limited);
    let wireless_linked = matches!(wireless_state, WirelessState::Connected | WirelessState::Limited);
    let dual_connected = wired_linked && wireless_linked;

    // Final primary selection honoring:
    // 1. Online interface with NM primary device / lowest-metric default route
    // 2. Any online interface (wired preferred on tie)
    // 3. Limited interface (wired carrier without IP preferred over disconnected)
    // 4. None
    let (primary_type, primary_state) = if wired_online && wireless_online {
        if nm_primary_is_wireless && !nm_primary_is_wired {
            (PrimaryType::Wireless, PrimaryState::Connected)
        } else if nm_primary_is_wired {
            (PrimaryType::Wired, PrimaryState::Connected)
        } else if (wireless_has_route && !wired_has_route)
            || (wired_has_route && wireless_has_route && wireless_metric < wired_metric)
        {
            (PrimaryType::Wireless, PrimaryState::Connected)
        } else {
            (PrimaryType::Wired, PrimaryState::Connected)
        }
    } else if wired_online {
        (PrimaryType::Wired, PrimaryState::Connected)
    } else if wireless_online {
        (PrimaryType::Wireless, PrimaryState::Connected)
    } else if wired_state == WiredState::Limited && wireless_state == WirelessState::Limited {
        if nm_primary_is_wireless || (wireless_has_route && !wired_has_route) {
            (PrimaryType::Wireless, PrimaryState::Limited)
        } else {
            (PrimaryType::Wired, PrimaryState::Limited)
        }
    } else if wired_state == WiredState::Limited {
        (PrimaryType::Wired, PrimaryState::Limited)
    } else if wireless_state == WirelessState::Limited {
        (PrimaryType::Wireless, PrimaryState::Limited)
    } else {
        (PrimaryType::None, PrimaryState::Disconnected)
    };

    let (interface, connection_name, ssid, signal_strength, ip, mac, gateway, dns) =
        match primary_type {
            PrimaryType::Wired => (
                wired_summary.interface.clone(),
                if wired_summary.connection_name.is_empty() {
                    wired_summary.interface.clone()
                } else {
                    wired_summary.connection_name.clone()
                },
                String::new(),
                0,
                wired_summary.ip.clone(),
                wired_summary.mac.clone(),
                wired_summary.gateway.clone(),
                wired_summary.dns.clone(),
            ),
            PrimaryType::Wireless => (
                wireless_summary.interface.clone(),
                if wireless_summary.ssid.is_empty() {
                    wireless_summary.connection_name.clone()
                } else {
                    wireless_summary.ssid.clone()
                },
                wireless_summary.ssid.clone(),
                wireless_summary.signal_strength,
                wireless_summary.ip.clone(),
                wireless_summary.mac.clone(),
                wireless_summary.gateway.clone(),
                wireless_summary.dns.clone(),
            ),
            PrimaryType::None => (
                String::new(),
                String::new(),
                String::new(),
                0,
                String::new(),
                String::new(),
                String::new(),
                Vec::new(),
            ),
        };

    let source = req
        .source
        .clone()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "sysfs".to_string());

    NetworkSnapshot {
        primary_type,
        primary_state,
        wired_state,
        wireless_state,
        interface,
        connection_name,
        ssid,
        signal_strength,
        ip,
        mac,
        gateway,
        dns,
        has_wired,
        has_wireless,
        wireless_enabled,
        dual_connected,
        source,
        wired: wired_summary,
        wireless: wireless_summary,
    }
}

fn read_trimmed(path: &Path) -> Option<String> {
    fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}

fn read_iface_ipv4_map() -> HashMap<String, String> {
    let mut map = HashMap::new();
    #[allow(unsafe_code)]
    unsafe {
        let mut ifap: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut ifap) != 0 || ifap.is_null() {
            return map;
        }
        let mut cur = ifap;
        while !cur.is_null() {
            let ifa = &*cur;
            if !ifa.ifa_name.is_null() && !ifa.ifa_addr.is_null() {
                let family = (*ifa.ifa_addr).sa_family as i32;
                if family == libc::AF_INET {
                    let sin = &*(ifa.ifa_addr as *const libc::sockaddr_in);
                    let octets = sin.sin_addr.s_addr.to_ne_bytes();
                    let ip = Ipv4Addr::new(octets[0], octets[1], octets[2], octets[3]);
                    if !ip.is_loopback() && !ip.is_unspecified() {
                        let name = std::ffi::CStr::from_ptr(ifa.ifa_name)
                            .to_string_lossy()
                            .into_owned();
                        map.entry(name).or_insert_with(|| ip.to_string());
                    }
                }
            }
            cur = ifa.ifa_next;
        }
        libc::freeifaddrs(ifap);
    }
    map
}

pub fn probe_network_sysfs() -> NetworkSnapshot {
    let routes = fs::read_to_string("/proc/net/route")
        .map(|raw| parse_default_routes(&raw))
        .unwrap_or_default();
    let system_dns = fs::read_to_string("/etc/resolv.conf")
        .map(|raw| parse_resolv_conf(&raw))
        .unwrap_or_default();
    let ipv4_map = read_iface_ipv4_map();

    let mut interfaces = Vec::new();
    if let Ok(entries) = fs::read_dir(Path::new("/sys/class/net")) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let dir = entry.path();
            let arphrd_type = read_trimmed(&dir.join("type")).and_then(|s| s.parse::<u32>().ok());
            let has_wireless_dir = dir.join("wireless").exists() || dir.join("phy80211").exists();
            let canonical_path = fs::canonicalize(&dir)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_default();
            let is_virtual_sysfs = canonical_path.contains("/devices/virtual/")
                || dir.join("bridge").exists()
                || dir.join("tun_flags").exists()
                || dir.join("bonding").exists();
            let carrier = read_trimmed(&dir.join("carrier")).and_then(|s| match s.as_str() {
                "1" => Some(true),
                "0" => Some(false),
                _ => None,
            });
            let operstate = read_trimmed(&dir.join("operstate")).unwrap_or_default();
            let mac = read_trimmed(&dir.join("address")).filter(|m| m != "00:00:00:00:00:00");
            let speed_mbps = read_trimmed(&dir.join("speed"))
                .and_then(|s| s.parse::<i32>().ok())
                .filter(|&v| v > 0);
            let duplex = read_trimmed(&dir.join("duplex")).filter(|s| !s.is_empty() && s != "unknown");
            let ipv4 = ipv4_map.get(&name).cloned();

            interfaces.push(InterfaceInput {
                name,
                arphrd_type,
                has_wireless_dir,
                is_virtual_sysfs,
                nm_device_type: None,
                nm_state: None,
                nm_connection_name: None,
                carrier,
                operstate,
                ipv4,
                mac,
                speed_mbps,
                duplex,
                ssid: None,
                signal_strength: None,
                gateway: None,
                dns: Vec::new(),
                has_default_route: false,
                route_metric: None,
                internet_reachable: None,
            });
        }
    }

    classify_network_snapshot(&ClassifyRequest {
        interfaces,
        wireless_enabled: None,
        nm_primary_device: None,
        nm_primary_type: None,
        nm_connectivity: None,
        source: Some("sysfs".to_string()),
        system_dns,
        default_routes: routes,
    })
}

pub fn classify_from_stdin() -> Result<NetworkSnapshot, String> {
    let mut buf = String::new();
    io::stdin()
        .read_to_string(&mut buf)
        .map_err(|e| format!("failed to read stdin: {e}"))?;
    let mut req: ClassifyRequest =
        serde_json::from_str(&buf).map_err(|e| format!("invalid classify json: {e}"))?;

    if req.default_routes.is_empty()
        && let Ok(raw) = fs::read_to_string("/proc/net/route")
    {
        req.default_routes = parse_default_routes(&raw);
    }
    if req.system_dns.is_empty()
        && let Ok(raw) = fs::read_to_string("/etc/resolv.conf")
    {
        req.system_dns = parse_resolv_conf(&raw);
    }

    // Enrich missing sysfs carrier/speed/duplex/wireless markers when running on Linux.
    for iface in &mut req.interfaces {
        let dir = Path::new("/sys/class/net").join(&iface.name);
        if !dir.exists() {
            continue;
        }
        if iface.arphrd_type.is_none() {
            iface.arphrd_type = read_trimmed(&dir.join("type")).and_then(|s| s.parse::<u32>().ok());
        }
        if !iface.has_wireless_dir {
            iface.has_wireless_dir = dir.join("wireless").exists() || dir.join("phy80211").exists();
        }
        if !iface.is_virtual_sysfs {
            let canonical_path = fs::canonicalize(&dir)
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_default();
            iface.is_virtual_sysfs = canonical_path.contains("/devices/virtual/")
                || dir.join("bridge").exists()
                || dir.join("tun_flags").exists()
                || dir.join("bonding").exists();
        }
        if iface.carrier.is_none() {
            iface.carrier = read_trimmed(&dir.join("carrier")).and_then(|s| match s.as_str() {
                "1" => Some(true),
                "0" => Some(false),
                _ => None,
            });
        }
        if iface.operstate.is_empty() {
            iface.operstate = read_trimmed(&dir.join("operstate")).unwrap_or_default();
        }
        if iface.speed_mbps.is_none() {
            iface.speed_mbps = read_trimmed(&dir.join("speed"))
                .and_then(|s| s.parse::<i32>().ok())
                .filter(|&v| v > 0);
        }
        if iface.duplex.is_none() {
            iface.duplex =
                read_trimmed(&dir.join("duplex")).filter(|s| !s.is_empty() && s != "unknown");
        }
        if iface.mac.is_none() {
            iface.mac = read_trimmed(&dir.join("address")).filter(|m| m != "00:00:00:00:00:00");
        }
    }

    Ok(classify_network_snapshot(&req))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wired_iface(name: &str, carrier: bool, ip: Option<&str>, metric: Option<u32>) -> InterfaceInput {
        InterfaceInput {
            name: name.to_string(),
            arphrd_type: Some(ARPHRD_ETHER),
            has_wireless_dir: false,
            is_virtual_sysfs: false,
            carrier: Some(carrier),
            operstate: if carrier { "up" } else { "down" }.to_string(),
            ipv4: ip.map(str::to_string),
            has_default_route: metric.is_some(),
            route_metric: metric,
            speed_mbps: if carrier { Some(1000) } else { None },
            duplex: if carrier { Some("full".to_string()) } else { None },
            ..Default::default()
        }
    }

    fn wifi_iface(name: &str, ssid: Option<&str>, ip: Option<&str>, signal: u8, metric: Option<u32>) -> InterfaceInput {
        let up = ssid.is_some();
        InterfaceInput {
            name: name.to_string(),
            arphrd_type: Some(ARPHRD_ETHER),
            has_wireless_dir: true,
            is_virtual_sysfs: false,
            carrier: Some(up),
            operstate: if up { "up" } else { "down" }.to_string(),
            ipv4: ip.map(str::to_string),
            ssid: ssid.map(str::to_string),
            signal_strength: if up { Some(signal) } else { None },
            has_default_route: metric.is_some(),
            route_metric: metric,
            ..Default::default()
        }
    }

    fn virtual_iface(name: &str, arphrd: u32, is_virtual_sysfs: bool, ip: Option<&str>) -> InterfaceInput {
        InterfaceInput {
            name: name.to_string(),
            arphrd_type: Some(arphrd),
            is_virtual_sysfs,
            carrier: Some(true),
            operstate: "up".to_string(),
            ipv4: ip.map(str::to_string),
            ..Default::default()
        }
    }

    #[test]
    fn classifies_predictable_and_usb_names_and_filters_virtual_interfaces() {
        assert_eq!(classify_interface(&wired_iface("enp0s3", true, Some("10.0.2.15"), Some(100))), InterfaceKind::Wired);
        assert_eq!(classify_interface(&wired_iface("ens33", true, Some("192.168.1.5"), Some(100))), InterfaceKind::Wired);
        assert_eq!(classify_interface(&wired_iface("enx00e04c680123", true, Some("192.168.2.9"), Some(100))), InterfaceKind::Wired);
        assert_eq!(classify_interface(&wifi_iface("wlp2s0", Some("Office"), Some("192.168.1.20"), 78, Some(600))), InterfaceKind::Wireless);
        assert_eq!(classify_interface(&wifi_iface("wlx123456abcdef", Some("Home"), Some("192.168.1.21"), 66, Some(600))), InterfaceKind::Wireless);

        assert_eq!(classify_interface(&virtual_iface("lo", 772, true, Some("127.0.0.1"))), InterfaceKind::Loopback);
        assert_eq!(classify_interface(&virtual_iface("docker0", ARPHRD_ETHER, true, Some("172.17.0.1"))), InterfaceKind::Virtual);
        assert_eq!(classify_interface(&virtual_iface("virbr0", ARPHRD_ETHER, true, Some("192.168.122.1"))), InterfaceKind::Virtual);
        assert_eq!(classify_interface(&virtual_iface("br-abc123", ARPHRD_ETHER, true, Some("172.18.0.1"))), InterfaceKind::Virtual);
        assert_eq!(classify_interface(&virtual_iface("veth1234", ARPHRD_ETHER, true, None)), InterfaceKind::Virtual);
        assert_eq!(classify_interface(&virtual_iface("tun0", 65534, true, Some("10.8.0.2"))), InterfaceKind::Virtual);
    }

    #[test]
    fn prefers_nm_device_type_over_arbitrary_name() {
        let mut custom_wifi = InterfaceInput {
            name: "net0".to_string(),
            arphrd_type: Some(ARPHRD_ETHER),
            has_wireless_dir: false,
            nm_device_type: Some(NM_DEVICE_TYPE_WIFI),
            nm_state: Some(NM_DEVICE_STATE_ACTIVATED),
            ..Default::default()
        };
        assert_eq!(classify_interface(&custom_wifi), InterfaceKind::Wireless);
        custom_wifi.nm_device_type = Some(NM_DEVICE_TYPE_ETHERNET);
        assert_eq!(classify_interface(&custom_wifi), InterfaceKind::Wired);
    }

    #[test]
    fn wired_only_without_wifi_hardware_in_vm() {
        let snap = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![
                virtual_iface("lo", 772, true, Some("127.0.0.1")),
                virtual_iface("docker0", ARPHRD_ETHER, true, Some("172.17.0.1")),
                virtual_iface("virbr0", ARPHRD_ETHER, true, Some("192.168.122.1")),
                wired_iface("enp0s3", true, Some("10.0.2.15"), Some(100)),
            ],
            ..Default::default()
        });
        assert_eq!(snap.primary_type, PrimaryType::Wired);
        assert_eq!(snap.primary_state, PrimaryState::Connected);
        assert_eq!(snap.wired_state, WiredState::Connected);
        assert_eq!(snap.wireless_state, WirelessState::Unavailable);
        assert!(!snap.has_wireless);
        assert!(!snap.dual_connected);
        assert_eq!(snap.interface, "enp0s3");
        assert_eq!(snap.ip, "10.0.2.15");
    }

    #[test]
    fn wifi_only_connected() {
        let snap = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![
                wired_iface("ens33", false, None, None),
                wifi_iface("wlp2s0", Some("LivingRoom-5G"), Some("192.168.50.88"), 82, Some(600)),
            ],
            wireless_enabled: Some(true),
            ..Default::default()
        });
        assert_eq!(snap.primary_type, PrimaryType::Wireless);
        assert_eq!(snap.primary_state, PrimaryState::Connected);
        assert_eq!(snap.wired_state, WiredState::Unplugged);
        assert_eq!(snap.wireless_state, WirelessState::Connected);
        assert_eq!(snap.ssid, "LivingRoom-5G");
        assert_eq!(snap.signal_strength, 82);
        assert_eq!(snap.interface, "wlp2s0");
    }

    #[test]
    fn dual_connected_preserves_both_and_follows_default_route_metric() {
        let snap = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![
                wired_iface("enx00e04c680123", true, Some("192.168.1.10"), Some(100)),
                wifi_iface("wlp3s0", Some("Studio-5G"), Some("192.168.1.11"), 90, Some(600)),
                virtual_iface("tun0", 65534, true, Some("10.8.0.2")),
            ],
            wireless_enabled: Some(true),
            ..Default::default()
        });
        assert!(snap.dual_connected);
        assert_eq!(snap.primary_type, PrimaryType::Wired);
        assert_eq!(snap.wired_state, WiredState::Connected);
        assert_eq!(snap.wireless_state, WirelessState::Connected);
        assert_eq!(snap.wired.interface, "enx00e04c680123");
        assert_eq!(snap.wired.ip, "192.168.1.10");
        assert_eq!(snap.wireless.interface, "wlp3s0");
        assert_eq!(snap.wireless.ssid, "Studio-5G");
        assert_eq!(snap.wireless.ip, "192.168.1.11");

        // When Wi-Fi has the lower default-route metric / NM primary device, Wi-Fi wins.
        let snap_wifi_primary = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![
                wired_iface("enp0s3", true, Some("192.168.1.10"), Some(700)),
                wifi_iface("wlp3s0", Some("Studio-5G"), Some("192.168.1.11"), 90, Some(200)),
            ],
            wireless_enabled: Some(true),
            nm_primary_device: Some("wlp3s0".to_string()),
            ..Default::default()
        });
        assert!(snap_wifi_primary.dual_connected);
        assert_eq!(snap_wifi_primary.primary_type, PrimaryType::Wireless);
        assert_eq!(snap_wifi_primary.wired_state, WiredState::Connected);
        assert_eq!(snap_wifi_primary.wireless_state, WirelessState::Connected);
    }

    #[test]
    fn wired_carrier_without_ip_is_limited_not_unplugged() {
        let snap = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![wired_iface("enp0s3", true, None, None)],
            ..Default::default()
        });
        assert_eq!(snap.wired_state, WiredState::Limited);
        assert_eq!(snap.primary_type, PrimaryType::Wired);
        assert_eq!(snap.primary_state, PrimaryState::Limited);
    }

    #[test]
    fn distinguishes_wifi_off_vs_disconnected_vs_unavailable() {
        let off = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![wifi_iface("wlp2s0", None, None, 0, None)],
            wireless_enabled: Some(false),
            ..Default::default()
        });
        assert_eq!(off.wireless_state, WirelessState::Off);
        assert_eq!(off.primary_type, PrimaryType::None);

        let disc = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![wifi_iface("wlp2s0", None, None, 0, None)],
            wireless_enabled: Some(true),
            ..Default::default()
        });
        assert_eq!(disc.wireless_state, WirelessState::Disconnected);
        assert_eq!(disc.primary_type, PrimaryType::None);

        let none = classify_network_snapshot(&ClassifyRequest {
            interfaces: vec![wired_iface("enp0s3", false, None, None)],
            ..Default::default()
        });
        assert_eq!(none.wired_state, WiredState::Unplugged);
        assert_eq!(none.wireless_state, WirelessState::Unavailable);
        assert_eq!(none.primary_type, PrimaryType::None);
    }

    #[test]
    fn parses_default_routes_ignoring_virtual_order() {
        let raw = "\
Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT
enp0s3\t00000000\t0202000A\t0003\t0\t0\t100\t00000000\t0\t0\t0
wlp2s0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0
docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0
";
        let routes = parse_default_routes(raw);
        assert_eq!(routes.len(), 2);
        assert_eq!(routes[0].interface, "enp0s3");
        assert_eq!(routes[0].metric, 100);
        assert_eq!(routes[1].interface, "wlp2s0");
        assert_eq!(routes[1].metric, 600);
    }
}
