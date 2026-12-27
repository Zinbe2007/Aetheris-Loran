// D-01 fault-injection LD_PRELOAD shim.
//
// 仅用于负向测试：让真实产品二进制在受限条件下执行 fork/waitpid/unshare，
// 以验证 fail-closed、EINTR 重试、2 秒超时与信号处理。生产构建不链接本文件。
//
// 编译：
//   gcc -shared -fPIC -O2 -Wall -ldl tests/d01_fault_injection.c -o d01_fault.so
//
// 用法（D01_FAULT 选择单次故障）：
//   D01_FAULT=fork_eagain         第一次 fork() 返回 -1/EAGAIN
//   D01_FAULT=waitpid_eintr_once  第一次 waitpid() 返回 -1/EINTR
//   D01_FAULT=waitpid_echild_once 第一次 waitpid() 返回 -1/ECHILD
//   D01_FAULT=unshare_eperm       unshare() 返回 -1/EPERM
//   D01_FAULT=timeout             子进程 unshare() 前挂起 5 秒
//   D01_FAULT=signal_kill         子进程在 unshare() 前被 SIGKILL 终止

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

static int g_fork_fired = 0;
static int g_waitpid_fired = 0;
static int g_unshare_fired = 0;

static const char *fault_mode(void)
{
    const char *mode = getenv("D01_FAULT");
    return mode ? mode : "";
}

pid_t fork(void)
{
    static pid_t (*real_fork)(void) = NULL;
    if (!real_fork)
        real_fork = (pid_t (*)(void))dlsym(RTLD_NEXT, "fork");

    if (!g_fork_fired && strcmp(fault_mode(), "fork_eagain") == 0) {
        g_fork_fired = 1;
        errno = EAGAIN;
        return -1;
    }
    return real_fork();
}

pid_t waitpid(pid_t pid, int *status, int options)
{
    static pid_t (*real_waitpid)(pid_t, int *, int) = NULL;
    if (!real_waitpid)
        real_waitpid = (pid_t (*)(pid_t, int *, int))dlsym(RTLD_NEXT, "waitpid");

    if (!g_waitpid_fired) {
        const char *mode = fault_mode();
        if (strcmp(mode, "waitpid_eintr_once") == 0) {
            g_waitpid_fired = 1;
            errno = EINTR;
            return -1;
        }
        if (strcmp(mode, "waitpid_echild_once") == 0) {
            g_waitpid_fired = 1;
            errno = ECHILD;
            return -1;
        }
    }
    return real_waitpid(pid, status, options);
}

int unshare(int flags)
{
    static int (*real_unshare)(int) = NULL;
    if (!real_unshare)
        real_unshare = (int (*)(int))dlsym(RTLD_NEXT, "unshare");

    if (!g_unshare_fired) {
        const char *mode = fault_mode();
        if (strcmp(mode, "timeout") == 0) {
            g_unshare_fired = 1;
            sleep(5);
            return 0;
        }
        if (strcmp(mode, "signal_kill") == 0) {
            g_unshare_fired = 1;
            raise(SIGKILL);
            _exit(1);
        }
        if (strcmp(mode, "unshare_eperm") == 0) {
            g_unshare_fired = 1;
            errno = EPERM;
            return -1;
        }
    }
    return real_unshare(flags);
}
