/*
 * ArxOS eBPF syscall monitor.
 *
 * The BPF programs use the stable raw syscall tracepoint context layout, so
 * this object does not need a generated vmlinux.h or target-kernel BTF.
 *
 * Build the BPF object:
 *   clang -O2 -g -target bpf -D__TARGET_ARCH_x86 -c ebpf_monitor.c \
 *       -o ebpf_monitor.bpf.o
 *
 * Build the userspace loader:
 *   clang -O2 -Wall -Wextra -DUSERSPACE_LOADER ebpf_monitor.c \
 *       -o arxos-ebpf-monitor -lbpf -lelf -lz
 */

#ifndef USERSPACE_LOADER

#include <linux/bpf.h>
#include <linux/types.h>
#include <bpf/bpf_helpers.h>

struct trace_entry {
    unsigned short common_type;
    unsigned char common_flags;
    unsigned char common_preempt_count;
    int common_pid;
};

struct trace_event_raw_sys_enter {
    struct trace_entry ent;
    long id;
    __u64 args[6];
};

enum event_type {
    EVENT_EXEC,
    EVENT_CONNECT,
    EVENT_FILE_ACCESS
};

struct security_event {
    enum event_type type;
    __u32 pid;
    __u32 uid;
    char comm[16];
    char filename_or_ip[256];
};

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 256 * 1024);
} ringbuf SEC(".maps");

char __license[] SEC("license") = "GPL";

static __always_inline struct security_event *
reserve_event(enum event_type type)
{
    struct security_event *event;
    __u64 pid_tgid;
    __u64 uid_gid;

    event = bpf_ringbuf_reserve(&ringbuf, sizeof(*event), 0);
    if (!event)
        return 0;

    event->type = type;
    pid_tgid = bpf_get_current_pid_tgid();
    event->pid = pid_tgid >> 32;
    uid_gid = bpf_get_current_uid_gid();
    event->uid = (__u32)uid_gid;
    event->filename_or_ip[0] = '\0';
    bpf_get_current_comm(event->comm, sizeof(event->comm));
    return event;
}

SEC("tracepoint/syscalls/sys_enter_execve")
int tracepoint__syscalls__sys_enter_execve(
    struct trace_event_raw_sys_enter *ctx)
{
    struct security_event *event = reserve_event(EVENT_EXEC);
    const char *filename;

    if (!event)
        return 0;

    filename = (const char *)(unsigned long)ctx->args[0];
    bpf_probe_read_user_str(event->filename_or_ip,
                            sizeof(event->filename_or_ip), filename);
    bpf_ringbuf_submit(event, 0);
    return 0;
}

SEC("tracepoint/syscalls/sys_enter_connect")
int tracepoint__syscalls__sys_enter_connect(
    struct trace_event_raw_sys_enter *ctx)
{
    struct security_event *event = reserve_event(EVENT_CONNECT);

    if (!event)
        return 0;

    /* The monitor records the syscall and process without logging raw pointers. */
    __builtin_memcpy(event->filename_or_ip, "connect", sizeof("connect"));
    bpf_ringbuf_submit(event, 0);
    return 0;
}

static __always_inline int is_sensitive_path(const char *path)
{
    return
        (path[0] == '/' && path[1] == 'e' && path[2] == 't' &&
         path[3] == 'c' && path[4] == '/' && path[5] == 's' &&
         path[6] == 'h' && path[7] == 'a' && path[8] == 'd' &&
         path[9] == 'o' && path[10] == 'w' && path[11] == '\0') ||
        (path[0] == '/' && path[1] == 'e' && path[2] == 't' &&
         path[3] == 'c' && path[4] == '/' && path[5] == 'p' &&
         path[6] == 'a' && path[7] == 's' && path[8] == 's' &&
         path[9] == 'w' && path[10] == 'd' && path[11] == '\0') ||
        (path[0] == '/' && path[1] == 'p' && path[2] == 'r' &&
         path[3] == 'o' && path[4] == 'c' && path[5] == '/' &&
         path[6] == 'k' && path[7] == 'c' && path[8] == 'o' &&
         path[9] == 'r' && path[10] == 'e' && path[11] == '\0');
}

SEC("tracepoint/syscalls/sys_enter_openat")
int tracepoint__syscalls__sys_enter_openat(
    struct trace_event_raw_sys_enter *ctx)
{
    char filepath[256] = {};
    const char *filename;
    struct security_event *event;
    long result;

    filename = (const char *)(unsigned long)ctx->args[1];
    result = bpf_probe_read_user_str(filepath, sizeof(filepath), filename);
    if (result <= 0 || !is_sensitive_path(filepath))
        return 0;

    event = reserve_event(EVENT_FILE_ACCESS);
    if (!event)
        return 0;

    __builtin_memcpy(event->filename_or_ip, filepath, sizeof(filepath));
    event->filename_or_ip[sizeof(event->filename_or_ip) - 1] = '\0';
    bpf_ringbuf_submit(event, 0);
    return 0;
}

#else

#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <bpf/libbpf.h>

static volatile sig_atomic_t exiting;

static void sig_handler(int sig)
{
    (void)sig;
    exiting = 1;
}

enum event_type {
    EVENT_EXEC,
    EVENT_CONNECT,
    EVENT_FILE_ACCESS
};

struct security_event {
    enum event_type type;
    unsigned int pid;
    unsigned int uid;
    char comm[16];
    char filename_or_ip[256];
};

static int handle_event(void *ctx, void *data, size_t data_sz)
{
    const struct security_event *event = data;
    const char *type_str = "UNKNOWN";

    (void)ctx;
    if (data_sz < sizeof(*event))
        return 0;

    switch (event->type) {
    case EVENT_EXEC:
        type_str = "EXEC";
        break;
    case EVENT_CONNECT:
        type_str = "CONNECT";
        break;
    case EVENT_FILE_ACCESS:
        type_str = "SENSITIVE_FILE_ACCESS";
        break;
    }

    printf("[EVENT: %s] PID: %u, UID: %u, COMM: %s, ARG: %s\n",
           type_str, event->pid, event->uid, event->comm,
           event->filename_or_ip);
    fflush(stdout);
    return 0;
}

int main(int argc, char **argv)
{
    const char *object_path = argc > 1
        ? argv[1] : "/opt/arxos/security/ebpf_monitor.bpf.o";
    struct bpf_link *links[3] = { NULL, NULL, NULL };
    size_t link_count = 0;
    struct ring_buffer *rb = NULL;
    struct bpf_object *obj = NULL;
    struct bpf_program *prog;
    struct rlimit rlim = {
        .rlim_cur = RLIM_INFINITY,
        .rlim_max = RLIM_INFINITY,
    };
    int err = 0;

    if (setrlimit(RLIMIT_MEMLOCK, &rlim) != 0)
        fprintf(stderr, "Warning: unable to raise RLIMIT_MEMLOCK: %s\n",
                strerror(errno));

    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);

    obj = bpf_object__open_file(object_path, NULL);
    if (!obj) {
        fprintf(stderr, "Out of memory while opening BPF object %s\n",
                object_path);
        err = -ENOMEM;
        goto cleanup;
    }
    err = (int)libbpf_get_error(obj);
    if (err) {
        obj = NULL;
        fprintf(stderr, "Failed to open BPF object %s: %s\n",
                object_path, strerror(-err));
        goto cleanup;
    }

    err = bpf_object__load(obj);
    if (err) {
        fprintf(stderr, "Failed to load BPF object: %s\n", strerror(-err));
        goto cleanup;
    }

    bpf_object__for_each_program(prog, obj) {
        struct bpf_link *link;

        if (link_count >= sizeof(links) / sizeof(links[0])) {
            fprintf(stderr, "The monitor has more programs than link slots\n");
            err = -E2BIG;
            goto cleanup;
        }

        link = bpf_program__attach(prog);
        err = (int)libbpf_get_error(link);
        if (err) {
            fprintf(stderr, "Failed to attach %s: %s\n",
                    bpf_program__name(prog), strerror(-err));
            goto cleanup;
        }
        links[link_count++] = link;
    }

    if (link_count == 0) {
        fprintf(stderr, "The BPF object contains no programs\n");
        err = -ENOENT;
        goto cleanup;
    }

    {
        int map_fd = bpf_object__find_map_fd_by_name(obj, "ringbuf");
        if (map_fd < 0) {
            fprintf(stderr, "Failed to find ringbuf map\n");
            err = map_fd;
            goto cleanup;
        }
        rb = ring_buffer__new(map_fd, handle_event, NULL, NULL);
        if (!rb) {
            fprintf(stderr, "Failed to create ring buffer\n");
            err = -ENOMEM;
            goto cleanup;
        }
    }

    printf("ArxOS eBPF monitor started; watching execve, connect, and sensitive openat calls.\n");
    while (!exiting) {
        err = ring_buffer__poll(rb, 250);
        if (err == -EINTR) {
            err = 0;
            break;
        }
        if (err < 0) {
            fprintf(stderr, "Error polling ring buffer: %s\n", strerror(-err));
            goto cleanup;
        }
    }

cleanup:
    if (rb)
        ring_buffer__free(rb);
    while (link_count > 0)
        bpf_link__destroy(links[--link_count]);
    if (obj)
        bpf_object__close(obj);
    return err < 0 ? 1 : err;
}

#endif
