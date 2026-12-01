/*
 * ebpf_monitor.c - ArxOS Security Monitoring using eBPF CO-RE
 *
 * This tool monitors critical system calls (execve, connect, openat)
 * to provide a baseline security audit trail for the ArxOS distribution.
 * It uses a single-file structure combining both the BPF program
 * (kernel-side) and the loader (userspace).
 *
 * License: GPL-2.0
 *
 * Compilation instructions (Requires clang and libbpf):
 * 1. Compile BPF program:
 *    clang -g -O2 -target bpf -D__TARGET_ARCH_x86 -I/usr/include/bpf -c ebpf_monitor.c -o ebpf_monitor.bpf.o
 * 2. Compile user-space loader:
 *    clang -g -O2 -Wall -I/usr/include/bpf -DUSERSPACE_LOADER ebpf_monitor.c -o ebpf_monitor -lbpf -lelf -lz
 */

#ifndef USERSPACE_LOADER
// -----------------------------------------------------------------------------
// BPF Kernel-Side Code
// -----------------------------------------------------------------------------

#include <vmlinux.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_core_read.h>
#include <bpf/bpf_tracing.h>

char __license[] SEC("license") = "GPL";

// Define Event Types
enum event_type {
    EVENT_EXEC,
    EVENT_CONNECT,
    EVENT_FILE_ACCESS
};

// Event structure for Ring Buffer
struct security_event {
    enum event_type type;
    __u32 pid;
    __u32 uid;
    char comm[16];
    char filename_or_ip[256];
};

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 256 * 1024); // 256 KB ring buffer
} ringbuf SEC(".maps");

// Tracepoint: execve
SEC("tracepoint/syscalls/sys_enter_execve")
int tracepoint__syscalls__sys_enter_execve(struct trace_event_raw_sys_enter *ctx)
{
    struct security_event *event;
    
    event = bpf_ringbuf_reserve(&ringbuf, sizeof(*event), 0);
    if (!event)
        return 0;
        
    event->type = EVENT_EXEC;
    __u64 pid_tgid = bpf_get_current_pid_tgid();
    event->pid = pid_tgid >> 32;
    __u64 uid_gid = bpf_get_current_uid_gid();
    event->uid = (__u32)uid_gid;
    
    bpf_get_current_comm(&event->comm, sizeof(event->comm));
    
    const char *filename_ptr = (const char *)ctx->args[0];
    bpf_probe_read_user_str(event->filename_or_ip, sizeof(event->filename_or_ip), filename_ptr);
    
    bpf_ringbuf_submit(event, 0);
    return 0;
}

// Tracepoint: connect
SEC("tracepoint/syscalls/sys_enter_connect")
int tracepoint__syscalls__sys_enter_connect(struct trace_event_raw_sys_enter *ctx)
{
    struct security_event *event;
    
    event = bpf_ringbuf_reserve(&ringbuf, sizeof(*event), 0);
    if (!event)
        return 0;
        
    event->type = EVENT_CONNECT;
    __u64 pid_tgid = bpf_get_current_pid_tgid();
    event->pid = pid_tgid >> 32;
    __u64 uid_gid = bpf_get_current_uid_gid();
    event->uid = (__u32)uid_gid;
    
    bpf_get_current_comm(&event->comm, sizeof(event->comm));
    
    // For simplicity, we just log that a connect was attempted and the address pointer address,
    // decoding the sockaddr correctly requires reading the struct sockaddr.
    struct sockaddr *addr_ptr = (struct sockaddr *)ctx->args[1];
    
    // Reading address family and port (ipv4/ipv6) is complex in raw tracepoints,
    // we capture the pointer for this boilerplate.
    __builtin_snprintf(event->filename_or_ip, sizeof(event->filename_or_ip), "Connect AddrPtr: %p", addr_ptr);
    
    bpf_ringbuf_submit(event, 0);
    return 0;
}

// Helper to check if string ends with or matches sensitive paths
static __always_inline int is_sensitive_path(const char *path)
{
    // A simplistic check in BPF (BPF has loop limits, we do a quick check)
    // Checking for "/etc/shadow", "/etc/passwd", "/proc/kcore"
    
    // Check "/etc/shadow"
    if (path[0] == '/' && path[1] == 'e' && path[2] == 't' && path[3] == 'c' && 
        path[4] == '/' && path[5] == 's' && path[6] == 'h' && path[7] == 'a' && 
        path[8] == 'd' && path[9] == 'o' && path[10] == 'w' && path[11] == '\0') {
        return 1;
    }
    // Check "/etc/passwd"
    if (path[0] == '/' && path[1] == 'e' && path[2] == 't' && path[3] == 'c' && 
        path[4] == '/' && path[5] == 'p' && path[6] == 'a' && path[7] == 's' && 
        path[8] == 's' && path[9] == 'w' && path[10] == 'd' && path[11] == '\0') {
        return 1;
    }
    // Check "/proc/kcore"
    if (path[0] == '/' && path[1] == 'p' && path[2] == 'r' && path[3] == 'o' && 
        path[4] == 'c' && path[5] == '/' && path[6] == 'k' && path[7] == 'c' && 
        path[8] == 'o' && path[9] == 'r' && path[10] == 'e' && path[11] == '\0') {
        return 1;
    }
    
    return 0;
}

// Tracepoint: openat
SEC("tracepoint/syscalls/sys_enter_openat")
int tracepoint__syscalls__sys_enter_openat(struct trace_event_raw_sys_enter *ctx)
{
    char filepath[256];
    const char *filename_ptr = (const char *)ctx->args[1];
    
    bpf_probe_read_user_str(filepath, sizeof(filepath), filename_ptr);
    
    if (!is_sensitive_path(filepath)) {
        return 0; // Filter out non-sensitive accesses
    }
    
    struct security_event *event;
    event = bpf_ringbuf_reserve(&ringbuf, sizeof(*event), 0);
    if (!event)
        return 0;
        
    event->type = EVENT_FILE_ACCESS;
    __u64 pid_tgid = bpf_get_current_pid_tgid();
    event->pid = pid_tgid >> 32;
    __u64 uid_gid = bpf_get_current_uid_gid();
    event->uid = (__u32)uid_gid;
    
    bpf_get_current_comm(&event->comm, sizeof(event->comm));
    __builtin_memcpy(event->filename_or_ip, filepath, sizeof(filepath));
    
    bpf_ringbuf_submit(event, 0);
    return 0;
}

#else
// -----------------------------------------------------------------------------
// User-Space Loader Code
// -----------------------------------------------------------------------------

#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <signal.h>
#include <bpf/libbpf.h>
#include <sys/resource.h>

static volatile bool exiting = false;

static void sig_handler(int sig)
{
    exiting = true;
}

// Definition matching the BPF program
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
    const struct security_event *e = data;
    
    const char *type_str = "UNKNOWN";
    switch(e->type) {
        case EVENT_EXEC: type_str = "EXEC"; break;
        case EVENT_CONNECT: type_str = "CONNECT"; break;
        case EVENT_FILE_ACCESS: type_str = "SENSITIVE_FILE_ACCESS"; break;
    }
    
    printf("[EVENT: %s] PID: %u, UID: %u, COMM: %s, ARG: %s\n",
           type_str, e->pid, e->uid, e->comm, e->filename_or_ip);
    
    return 0;
}

int main(int argc, char **argv)
{
    struct ring_buffer *rb = NULL;
    struct bpf_object *obj;
    int err;
    
    // Bump RLIMIT_MEMLOCK to allow BPF sub-system to do its thing
    struct rlimit rlim = {
        .rlim_cur = RLIM_INFINITY,
        .rlim_max = RLIM_INFINITY,
    };
    setrlimit(RLIMIT_MEMLOCK, &rlim);

    // Set up signal handlers for graceful shutdown
    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    
    // Load and verify BPF application
    printf("Loading eBPF monitor...\n");
    obj = bpf_object__open_file("ebpf_monitor.bpf.o", NULL);
    if (libbpf_get_error(obj)) {
        fprintf(stderr, "Failed to open BPF object\n");
        return 1;
    }
    
    err = bpf_object__load(obj);
    if (err) {
        fprintf(stderr, "Failed to load BPF object\n");
        return 1;
    }
    
    // Attach tracepoints
    struct bpf_program *prog;
    bpf_object__for_each_program(prog, obj) {
        struct bpf_link *link = bpf_program__attach(prog);
        if (libbpf_get_error(link)) {
            fprintf(stderr, "Failed to attach program: %s\n", bpf_program__name(prog));
            return 1;
        }
    }
    
    // Set up ring buffer polling
    int map_fd = bpf_object__find_map_fd_by_name(obj, "ringbuf");
    if (map_fd < 0) {
        fprintf(stderr, "Failed to find ringbuf map\n");
        return 1;
    }
    
    rb = ring_buffer__new(map_fd, handle_event, NULL, NULL);
    if (!rb) {
        fprintf(stderr, "Failed to create ring buffer\n");
        return 1;
    }
    
    printf("eBPF monitor loaded successfully. Press Ctrl+C to exit.\n");
    printf("Monitoring system calls (execve, connect, openat to sensitive files)...\n");
    
    // Poll the ring buffer
    while (!exiting) {
        err = ring_buffer__poll(rb, 100 /* timeout, ms */);
        if (err == -EINTR) {
            err = 0;
            break;
        }
        if (err < 0) {
            printf("Error polling ring buffer: %d\n", err);
            break;
        }
    }
    
    // Clean up
    ring_buffer__free(rb);
    bpf_object__close(obj);
    printf("Exiting eBPF monitor.\n");
    return 0;
}

#endif // USERSPACE_LOADER
