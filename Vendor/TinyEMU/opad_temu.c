/*
 * OPad Headless RISC-V 64 TinyEMU Bridge
 * MIT License — Copyright (c) OPad Contributors.
 * Built atop Fabrice Bellard's TinyEMU (MIT) and BSD-3-Clause libslirp.
 */

#include "include/opad_temu.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <pthread/qos.h>
#endif

#include "upstream/cutils.h"
#include "upstream/iomem.h"
#include "upstream/pci.h"
#include "upstream/virtio.h"
#include "upstream/machine.h"
#include "upstream/slirp/libslirp.h"

#define OPAD_TEMU_MAX_EXEC_CYCLE 500000
#define OPAD_TEMU_ACTIVE_SLEEP_MS     4
#define OPAD_TEMU_IDLE_SLEEP_MS       40
#define OPAD_TEMU_DEEP_IDLE_SLEEP_MS  100
#define OPAD_TEMU_IDLE_HOLD_MS        250
#define OPAD_TEMU_DEEP_IDLE_HOLD_MS   5000
#define OPAD_TEMU_SECTOR_SIZE         512

static atomic_uint_fast64_t g_last_net_activity_ms = 0;

static uint64_t opad_monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

/* ---------- Block Device (64-bit raw/ext4 file, never calls exit) ---------- */

typedef struct {
    FILE *f;
    int64_t nb_sectors;
    bool readonly;
} OpadBlockFile;

static int64_t opad_bf_get_sector_count(BlockDevice *bs) {
    OpadBlockFile *bf = (OpadBlockFile *)bs->opaque;
    return bf->nb_sectors;
}

static int opad_bf_read_async(BlockDevice *bs, uint64_t sector_num,
                              uint8_t *buf, int n,
                              BlockDeviceCompletionFunc *cb, void *opaque) {
    (void)cb;
    (void)opaque;
    OpadBlockFile *bf = (OpadBlockFile *)bs->opaque;
    if (!bf->f || (int64_t)(sector_num + (uint64_t)n) > bf->nb_sectors) {
        return -1;
    }
    if (fseeko(bf->f, (off_t)(sector_num * OPAD_TEMU_SECTOR_SIZE), SEEK_SET) != 0) {
        return -1;
    }
    size_t want = (size_t)n * OPAD_TEMU_SECTOR_SIZE;
    size_t got = fread(buf, 1, want, bf->f);
    if (got < want) {
        memset(buf + got, 0, want - got);
    }
    return 0;
}

static int opad_bf_write_async(BlockDevice *bs, uint64_t sector_num,
                               const uint8_t *buf, int n,
                               BlockDeviceCompletionFunc *cb, void *opaque) {
    (void)cb;
    (void)opaque;
    OpadBlockFile *bf = (OpadBlockFile *)bs->opaque;
    if (!bf->f || bf->readonly || (int64_t)(sector_num + (uint64_t)n) > bf->nb_sectors) {
        return -1;
    }
    if (fseeko(bf->f, (off_t)(sector_num * OPAD_TEMU_SECTOR_SIZE), SEEK_SET) != 0) {
        return -1;
    }
    size_t want = (size_t)n * OPAD_TEMU_SECTOR_SIZE;
    if (fwrite(buf, 1, want, bf->f) != want) {
        return -1;
    }
    return 0;
}

static BlockDevice *opad_block_init(const char *path, bool readonly, char *err, size_t err_cap) {
    FILE *f = fopen(path, readonly ? "rb" : "r+b");
    if (!f) {
        snprintf(err, err_cap, "cannot open disk image %s: %s", path, strerror(errno));
        return NULL;
    }
    if (fseeko(f, 0, SEEK_END) != 0) {
        fclose(f);
        snprintf(err, err_cap, "cannot seek disk image %s", path);
        return NULL;
    }
    off_t size = ftello(f);
    if (size < OPAD_TEMU_SECTOR_SIZE) {
        fclose(f);
        snprintf(err, err_cap, "disk image %s is too small", path);
        return NULL;
    }
    BlockDevice *bs = mallocz(sizeof(*bs));
    OpadBlockFile *bf = mallocz(sizeof(*bf));
    bf->f = f;
    bf->nb_sectors = (int64_t)(size / OPAD_TEMU_SECTOR_SIZE);
    bf->readonly = readonly;
    bs->opaque = bf;
    bs->get_sector_count = opad_bf_get_sector_count;
    bs->read_async = opad_bf_read_async;
    bs->write_async = opad_bf_write_async;
    return bs;
}

static void opad_block_close(BlockDevice *bs) {
    if (!bs) return;
    OpadBlockFile *bf = (OpadBlockFile *)bs->opaque;
    if (bf) {
        if (bf->f) {
            fflush(bf->f);
            fclose(bf->f);
        }
        free(bf);
    }
    free(bs);
}

/* ---------- Slirp Ethernet Device (BSD-3-Clause user-mode NAT) ---------- */

static void opad_slirp_write_packet(EthernetDevice *net, const uint8_t *buf, int len) {
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp && buf && len > 0) {
        atomic_store_explicit(&g_last_net_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
        slirp_input(slirp, buf, len);
    }
}

int slirp_can_output(void *opaque) {
    EthernetDevice *net = (EthernetDevice *)opaque;
    return net && net->device_can_write_packet ? net->device_can_write_packet(net) : 0;
}

void slirp_output(void *opaque, const uint8_t *pkt, int pkt_len) {
    EthernetDevice *net = (EthernetDevice *)opaque;
    if (net && net->device_write_packet) {
        if (pkt && pkt_len > 0) {
            atomic_store_explicit(&g_last_net_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
        }
        net->device_write_packet(net, (uint8_t *)pkt, pkt_len);
    }
}

static void opad_slirp_select_fill(EthernetDevice *net, int *pfd_max,
                                   fd_set *rfds, fd_set *wfds, fd_set *efds,
                                   int *pdelay) {
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp) {
        slirp_select_fill(slirp, pfd_max, rfds, wfds, efds);
    }
    (void)pdelay;
}

static void opad_slirp_select_poll(EthernetDevice *net,
                                   fd_set *rfds, fd_set *wfds, fd_set *efds,
                                   int select_ret) {
    Slirp *slirp = (Slirp *)net->opaque;
    if (slirp) {
        slirp_select_poll(slirp, rfds, wfds, efds, (select_ret <= 0));
    }
}

static EthernetDevice *opad_slirp_init(uint16_t hostfwd_host, uint16_t hostfwd_guest) {
    struct in_addr net_addr = { .s_addr = htonl(0x0a000200) }; /* 10.0.2.0 */
    struct in_addr mask     = { .s_addr = htonl(0xffffff00) }; /* 255.255.255.0 */
    struct in_addr host     = { .s_addr = htonl(0x0a000202) }; /* 10.0.2.2 */
    struct in_addr dhcp     = { .s_addr = htonl(0x0a00020f) }; /* 10.0.2.15 */
    struct in_addr dns      = { .s_addr = htonl(0x0a000203) }; /* 10.0.2.3 */

    EthernetDevice *net = mallocz(sizeof(*net));
    Slirp *slirp = slirp_init(0, net_addr, mask, host, "opad-linux", "", NULL, dhcp, dns, net);
    if (!slirp) {
        free(net);
        return NULL;
    }

    if (hostfwd_host > 0 && hostfwd_guest > 0) {
        struct in_addr bind_lo = { .s_addr = htonl(INADDR_LOOPBACK) };
        struct in_addr guest_ip = dhcp;
        slirp_add_hostfwd(slirp, 0, bind_lo, hostfwd_host, guest_ip, hostfwd_guest);
    }

    net->mac_addr[0] = 0x02;
    net->mac_addr[1] = 0x4f;
    net->mac_addr[2] = 0x50;
    net->mac_addr[3] = 0x41;
    net->mac_addr[4] = 0x44;
    net->mac_addr[5] = 0x01;
    net->opaque = slirp;
    net->write_packet = opad_slirp_write_packet;
    net->select_fill = opad_slirp_select_fill;
    net->select_poll = opad_slirp_select_poll;
    return net;
}

/* ---------- VM Handle & VirtIO Console ---------- */

struct opad_temu {
    VirtMachine *machine;
    CharacterDevice *console;
    BlockDevice *block_dev;
    FSDevice *fs_dev;
    EthernetDevice *net_dev;

    opad_temu_callbacks_t cb;

    int stdin_pipe[2];
    int ctrl_pipe[2];

    pthread_t thread;
    bool thread_started;
    atomic_bool running;
    atomic_bool stop_requested;
    atomic_bool paused;

    pthread_mutex_t state_mu;
    pthread_cond_t pause_cv;
    int cols;
    int rows;
    bool resize_pending;
    atomic_uint_fast64_t last_activity_ms;
};

static pthread_mutex_t g_vm_active_mu = PTHREAD_MUTEX_INITIALIZER;
static bool g_vm_active = false;

static void opad_console_write_data(void *opaque, const uint8_t *buf, int len) {
    opad_temu_t *vm = (opad_temu_t *)opaque;
    if (vm && vm->cb.on_stdout && buf && len > 0) {
        atomic_store_explicit(&vm->last_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
        vm->cb.on_stdout(vm->cb.ctx, buf, (size_t)len);
    }
}

static int opad_console_read_data(void *opaque, uint8_t *buf, int len) {
    opad_temu_t *vm = (opad_temu_t *)opaque;
    if (!vm || !buf || len <= 0) return 0;
    ssize_t r = read(vm->stdin_pipe[0], buf, (size_t)len);
    return (r > 0) ? (int)r : 0;
}

static void set_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
}

static void wake_ctrl(opad_temu_t *vm) {
    if (!vm || vm->ctrl_pipe[1] < 0) return;
    uint8_t b = 1;
    ssize_t ignored = write(vm->ctrl_pipe[1], &b, 1);
    (void)ignored;
}

static void drain_ctrl(opad_temu_t *vm) {
    uint8_t tmp[64];
    while (read(vm->ctrl_pipe[0], tmp, sizeof(tmp)) > 0) {}
}

static bool read_file_to_vm_entry(const char *path, VMFileEntry *entry, char *err, size_t err_cap) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        snprintf(err, err_cap, "cannot open %s: %s", path, strerror(errno));
        return false;
    }
    if (fseeko(f, 0, SEEK_END) != 0) {
        fclose(f);
        snprintf(err, err_cap, "cannot seek %s", path);
        return false;
    }
    off_t sz = ftello(f);
    if (sz <= 0 || sz > (256 * 1024 * 1024)) {
        fclose(f);
        snprintf(err, err_cap, "invalid file size for %s", path);
        return false;
    }
    if (fseeko(f, 0, SEEK_SET) != 0) {
        fclose(f);
        snprintf(err, err_cap, "cannot rewind %s", path);
        return false;
    }
    uint8_t *buf = malloc((size_t)sz);
    if (!buf) {
        fclose(f);
        snprintf(err, err_cap, "out of memory loading %s", path);
        return false;
    }
    if (fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        free(buf);
        fclose(f);
        snprintf(err, err_cap, "short read loading %s", path);
        return false;
    }
    fclose(f);
    entry->filename = strdup(path);
    entry->buf = buf;
    entry->len = (int)sz;
    return true;
}

static void *opad_temu_thread_main(void *arg) {
    opad_temu_t *vm = (opad_temu_t *)arg;
#ifdef __APPLE__
    /* USER_INITIATED keeps interactive terminal/network snappy without preempting UI @MainActor on P-cores. */
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    pthread_setname_np("org.omarchypad.tinyemu.riscv64");
#endif

    atomic_store_explicit(&vm->last_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
    VirtMachine *m = vm->machine;
    while (!atomic_load(&vm->stop_requested)) {
        /* Handle pause cleanly with 0% CPU usage. */
        if (atomic_load(&vm->paused)) {
            pthread_mutex_lock(&vm->state_mu);
            while (atomic_load(&vm->paused) && !atomic_load(&vm->stop_requested)) {
                pthread_cond_wait(&vm->pause_cv, &vm->state_mu);
            }
            pthread_mutex_unlock(&vm->state_mu);
            if (atomic_load(&vm->stop_requested)) break;
            atomic_store_explicit(&vm->last_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
        }

        uint64_t now_ms = opad_monotonic_ms();
        uint64_t console_ms = atomic_load_explicit(&vm->last_activity_ms, memory_order_relaxed);
        uint64_t net_ms = atomic_load_explicit(&g_last_net_activity_ms, memory_order_relaxed);
        uint64_t last_ms = console_ms >= net_ms ? console_ms : net_ms;
        uint64_t quiet_ms = now_ms >= last_ms ? (now_ms - last_ms) : 0;
        int max_sleep = quiet_ms < OPAD_TEMU_IDLE_HOLD_MS
            ? OPAD_TEMU_ACTIVE_SLEEP_MS
            : (quiet_ms < OPAD_TEMU_DEEP_IDLE_HOLD_MS ? OPAD_TEMU_IDLE_SLEEP_MS : OPAD_TEMU_DEEP_IDLE_SLEEP_MS);
        int delay = virt_machine_get_sleep_duration(m, max_sleep);

        fd_set rfds, wfds, efds;
        FD_ZERO(&rfds);
        FD_ZERO(&wfds);
        FD_ZERO(&efds);
        int fd_max = -1;

        if (vm->ctrl_pipe[0] >= 0 && vm->ctrl_pipe[0] < FD_SETSIZE) {
            FD_SET(vm->ctrl_pipe[0], &rfds);
            if (vm->ctrl_pipe[0] > fd_max) fd_max = vm->ctrl_pipe[0];
        }

        bool can_write_console = (m->console_dev && virtio_console_can_write_data(m->console_dev));
        if (can_write_console) {
            if (vm->stdin_pipe[0] >= 0 && vm->stdin_pipe[0] < FD_SETSIZE) {
                FD_SET(vm->stdin_pipe[0], &rfds);
                if (vm->stdin_pipe[0] > fd_max) fd_max = vm->stdin_pipe[0];
            }
            bool do_resize = false;
            int r_cols = 80, r_rows = 24;
            pthread_mutex_lock(&vm->state_mu);
            if (vm->resize_pending) {
                do_resize = true;
                r_cols = vm->cols;
                r_rows = vm->rows;
                vm->resize_pending = false;
            }
            pthread_mutex_unlock(&vm->state_mu);
            if (do_resize) {
                virtio_console_resize_event(m->console_dev, r_cols, r_rows);
            }
        }

        if (m->net) {
            m->net->select_fill(m->net, &fd_max, &rfds, &wfds, &efds, &delay);
        }

        struct timeval tv;
        tv.tv_sec = delay / 1000;
        tv.tv_usec = (delay % 1000) * 1000;
        int ret = select(fd_max + 1, &rfds, &wfds, &efds, &tv);

        if (ret > 0 && vm->ctrl_pipe[0] >= 0 && FD_ISSET(vm->ctrl_pipe[0], &rfds)) {
            drain_ctrl(vm);
        }

        if (m->net) {
            m->net->select_poll(m->net, &rfds, &wfds, &efds, ret);
        }

        if (ret > 0 && can_write_console && vm->stdin_pipe[0] >= 0 && FD_ISSET(vm->stdin_pipe[0], &rfds)) {
            uint8_t buf[256];
            int avail = virtio_console_get_write_len(m->console_dev);
            if (avail > (int)sizeof(buf)) avail = (int)sizeof(buf);
            if (avail > 0) {
                int got = opad_console_read_data(vm, buf, avail);
                if (got > 0) {
                    atomic_store_explicit(&vm->last_activity_ms, opad_monotonic_ms(), memory_order_relaxed);
                    virtio_console_write_data(m->console_dev, buf, got);
                }
            }
        }

        if (!atomic_load(&vm->stop_requested) && !atomic_load(&vm->paused)) {
            virt_machine_interp(m, OPAD_TEMU_MAX_EXEC_CYCLE);
        }
    }

    atomic_store(&vm->running, false);
    if (vm->cb.on_exit) {
        vm->cb.on_exit(vm->cb.ctx, 0, NULL);
    }
    return NULL;
}

opad_temu_t *opad_temu_start(
    const opad_temu_config_t *cfg,
    const opad_temu_callbacks_t *cb,
    char *err_buf,
    size_t err_cap
) {
    char fallback_err[256];
    if (!err_buf || err_cap == 0) {
        err_buf = fallback_err;
        err_cap = sizeof(fallback_err);
    }
    err_buf[0] = 0;

    if (!cfg || !cfg->bios_path || cfg->bios_path[0] == 0) {
        snprintf(err_buf, err_cap, "bios_path is required");
        return NULL;
    }

    pthread_mutex_lock(&g_vm_active_mu);
    if (g_vm_active) {
        pthread_mutex_unlock(&g_vm_active_mu);
        snprintf(err_buf, err_cap, "another TinyEMU VM instance is already active");
        return NULL;
    }
    g_vm_active = true;
    pthread_mutex_unlock(&g_vm_active_mu);

    opad_temu_t *vm = calloc(1, sizeof(*vm));
    if (!vm) {
        pthread_mutex_lock(&g_vm_active_mu);
        g_vm_active = false;
        pthread_mutex_unlock(&g_vm_active_mu);
        snprintf(err_buf, err_cap, "out of memory");
        return NULL;
    }

    vm->stdin_pipe[0] = vm->stdin_pipe[1] = -1;
    vm->ctrl_pipe[0] = vm->ctrl_pipe[1] = -1;
    if (cb) vm->cb = *cb;
    vm->cols = (cfg->initial_cols > 0) ? cfg->initial_cols : 80;
    vm->rows = (cfg->initial_rows > 0) ? cfg->initial_rows : 24;
    vm->resize_pending = true;
    pthread_mutex_init(&vm->state_mu, NULL);
    pthread_cond_init(&vm->pause_cv, NULL);

    if (pipe(vm->stdin_pipe) != 0 || pipe(vm->ctrl_pipe) != 0) {
        snprintf(err_buf, err_cap, "pipe() failed: %s", strerror(errno));
        goto fail;
    }
    set_nonblock(vm->stdin_pipe[0]);
    set_nonblock(vm->stdin_pipe[1]);
    set_nonblock(vm->ctrl_pipe[0]);
    set_nonblock(vm->ctrl_pipe[1]);

    VirtMachineParams p;
    virt_machine_set_defaults(&p);
    p.vmc = &riscv_machine_class;
    p.machine_name = strdup("riscv64");

    uint32_t ram_mb = cfg->ram_mb == 0 ? 512 : cfg->ram_mb;
    if (ram_mb < 64) ram_mb = 64;
    if (ram_mb > 1024) ram_mb = 1024;
    p.ram_size = (uint64_t)ram_mb << 20;
    p.rtc_real_time = TRUE;

    if (!read_file_to_vm_entry(cfg->bios_path, &p.files[VM_FILE_BIOS], err_buf, err_cap)) {
        virt_machine_free_config(&p);
        goto fail;
    }
    if (cfg->kernel_path && cfg->kernel_path[0] != 0) {
        if (!read_file_to_vm_entry(cfg->kernel_path, &p.files[VM_FILE_KERNEL], err_buf, err_cap)) {
            virt_machine_free_config(&p);
            goto fail;
        }
    }
    if (cfg->initrd_path && cfg->initrd_path[0] != 0) {
        if (!read_file_to_vm_entry(cfg->initrd_path, &p.files[VM_FILE_INITRD], err_buf, err_cap)) {
            virt_machine_free_config(&p);
            goto fail;
        }
    }

    /* VirtIO console wired directly to SwiftTerm callbacks */
    vm->console = mallocz(sizeof(*vm->console));
    vm->console->opaque = vm;
    vm->console->write_data = opad_console_write_data;
    vm->console->read_data = opad_console_read_data;
    p.console = vm->console;

    /* Optional persistent ext4/raw block device (/dev/vda) */
    if (cfg->disk_path && cfg->disk_path[0] != 0) {
        vm->block_dev = opad_block_init(cfg->disk_path, cfg->disk_readonly, err_buf, err_cap);
        if (!vm->block_dev) {
            virt_machine_free_config(&p);
            goto fail;
        }
        p.tab_drive[0].block_dev = vm->block_dev;
        p.drive_count = 1;
    }

    /* Optional sandboxed virtio-9p shared directory (OPad ~/Documents -> /workspace) */
    if (cfg->shared_dir_path && cfg->shared_dir_path[0] != 0) {
        vm->fs_dev = fs_disk_init(cfg->shared_dir_path);
        if (!vm->fs_dev) {
            snprintf(err_buf, err_cap, "cannot mount 9p directory: %s", cfg->shared_dir_path);
            virt_machine_free_config(&p);
            goto fail;
        }
        const char *tag = (cfg->shared_tag && cfg->shared_tag[0] != 0) ? cfg->shared_tag : "/dev/root";
        p.tab_fs[0].tag = strdup(tag);
        p.tab_fs[0].fs_dev = vm->fs_dev;
        p.fs_count = 1;
    }

    /* Optional BSD slirp user-space NAT (virtio-net) */
    if (cfg->enable_net) {
        vm->net_dev = opad_slirp_init(cfg->hostfwd_host_port, cfg->hostfwd_guest_port);
        if (!vm->net_dev) {
            snprintf(err_buf, err_cap, "failed to initialize slirp networking");
            virt_machine_free_config(&p);
            goto fail;
        }
        p.tab_eth[0].net = vm->net_dev;
        p.eth_count = 1;
    }

    /* Kernel cmdline + host UTC epoch & CSPRNG seed so TLS & CRNG work immediately on boot */
    const char *base_cmd = (cfg->cmdline && cfg->cmdline[0] != 0)
        ? cfg->cmdline
        : "console=hvc0 root=/dev/vda rw init=/sbin/opad-init quiet";
    vm_add_cmdline(&p, base_cmd);
    if (!strstr(base_cmd, "opad_epoch=")) {
        struct timespec ts;
        if (clock_gettime(CLOCK_REALTIME, &ts) == 0) {
            char epoch_arg[64];
            snprintf(epoch_arg, sizeof(epoch_arg), "opad_epoch=%lld", (long long)ts.tv_sec);
            vm_add_cmdline(&p, epoch_arg);
        }
    }
    if (!strstr(base_cmd, "opad_seed=")) {
        uint8_t seed_raw[32];
        arc4random_buf(seed_raw, sizeof(seed_raw));
        char seed_arg[16 + 64 + 1];
        memcpy(seed_arg, "opad_seed=", 10);
        static const char hex[] = "0123456789abcdef";
        for (int i = 0; i < 32; i++) {
            seed_arg[10 + i * 2] = hex[(seed_raw[i] >> 4) & 0xF];
            seed_arg[10 + i * 2 + 1] = hex[seed_raw[i] & 0xF];
        }
        seed_arg[10 + 64] = '\0';
        vm_add_cmdline(&p, seed_arg);
    }

    vm->machine = virt_machine_init(&p);
    virt_machine_free_config(&p);
    if (!vm->machine) {
        snprintf(err_buf, err_cap, "virt_machine_init failed");
        goto fail;
    }

    atomic_store(&vm->running, true);
    atomic_store(&vm->stop_requested, false);
    atomic_store(&vm->paused, false);

    if (pthread_create(&vm->thread, NULL, opad_temu_thread_main, vm) != 0) {
        atomic_store(&vm->running, false);
        snprintf(err_buf, err_cap, "pthread_create failed: %s", strerror(errno));
        goto fail;
    }
    vm->thread_started = true;
    return vm;

fail:
    if (vm->machine) virt_machine_end(vm->machine);
    if (vm->net_dev) {
        if (vm->net_dev->opaque) slirp_cleanup((Slirp *)vm->net_dev->opaque);
        free(vm->net_dev);
    }
    if (vm->fs_dev) fs_end(vm->fs_dev);
    if (vm->block_dev) opad_block_close(vm->block_dev);
    if (vm->console) free(vm->console);
    if (vm->stdin_pipe[0] >= 0) close(vm->stdin_pipe[0]);
    if (vm->stdin_pipe[1] >= 0) close(vm->stdin_pipe[1]);
    if (vm->ctrl_pipe[0] >= 0) close(vm->ctrl_pipe[0]);
    if (vm->ctrl_pipe[1] >= 0) close(vm->ctrl_pipe[1]);
    pthread_cond_destroy(&vm->pause_cv);
    pthread_mutex_destroy(&vm->state_mu);
    free(vm);
    pthread_mutex_lock(&g_vm_active_mu);
    g_vm_active = false;
    pthread_mutex_unlock(&g_vm_active_mu);
    return NULL;
}

int opad_temu_write_stdin(opad_temu_t *vm, const uint8_t *bytes, size_t len) {
    if (!vm || !bytes || len == 0 || !atomic_load(&vm->running)) return 0;
    size_t total = 0;
    while (total < len) {
        ssize_t w = write(vm->stdin_pipe[1], bytes + total, len - total);
        if (w > 0) {
            total += (size_t)w;
        } else if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else {
            break;
        }
    }
    wake_ctrl(vm);
    return (int)total;
}

void opad_temu_resize(opad_temu_t *vm, int cols, int rows) {
    if (!vm || cols <= 0 || rows <= 0) return;
    pthread_mutex_lock(&vm->state_mu);
    vm->cols = cols;
    vm->rows = rows;
    vm->resize_pending = true;
    pthread_mutex_unlock(&vm->state_mu);
    wake_ctrl(vm);
}

void opad_temu_pause(opad_temu_t *vm) {
    if (!vm) return;
    atomic_store(&vm->paused, true);
    wake_ctrl(vm);
}

void opad_temu_resume(opad_temu_t *vm) {
    if (!vm) return;
    pthread_mutex_lock(&vm->state_mu);
    atomic_store(&vm->paused, false);
    pthread_cond_broadcast(&vm->pause_cv);
    pthread_mutex_unlock(&vm->state_mu);
    wake_ctrl(vm);
}

void opad_temu_stop(opad_temu_t *vm) {
    if (!vm) return;
    atomic_store(&vm->stop_requested, true);
    pthread_mutex_lock(&vm->state_mu);
    atomic_store(&vm->paused, false);
    pthread_cond_broadcast(&vm->pause_cv);
    pthread_mutex_unlock(&vm->state_mu);
    wake_ctrl(vm);

    if (vm->thread_started) {
        pthread_join(vm->thread, NULL);
        vm->thread_started = false;
    }

    if (vm->machine) {
        virt_machine_end(vm->machine);
        vm->machine = NULL;
    }
    if (vm->net_dev) {
        if (vm->net_dev->opaque) {
            slirp_cleanup((Slirp *)vm->net_dev->opaque);
        }
        free(vm->net_dev);
        vm->net_dev = NULL;
    }
    if (vm->fs_dev) {
        fs_end(vm->fs_dev);
        vm->fs_dev = NULL;
    }
    if (vm->block_dev) {
        opad_block_close(vm->block_dev);
        vm->block_dev = NULL;
    }
    if (vm->console) {
        free(vm->console);
        vm->console = NULL;
    }
    if (vm->stdin_pipe[0] >= 0) close(vm->stdin_pipe[0]);
    if (vm->stdin_pipe[1] >= 0) close(vm->stdin_pipe[1]);
    if (vm->ctrl_pipe[0] >= 0) close(vm->ctrl_pipe[0]);
    if (vm->ctrl_pipe[1] >= 0) close(vm->ctrl_pipe[1]);
    pthread_cond_destroy(&vm->pause_cv);
    pthread_mutex_destroy(&vm->state_mu);
    free(vm);

    pthread_mutex_lock(&g_vm_active_mu);
    g_vm_active = false;
    pthread_mutex_unlock(&g_vm_active_mu);
}

bool opad_temu_is_running(opad_temu_t *vm) {
    return vm ? atomic_load(&vm->running) : false;
}

uint64_t opad_temu_idle_ms(opad_temu_t *vm) {
    if (!vm) return 0;
    uint64_t now_ms = opad_monotonic_ms();
    uint64_t console_ms = atomic_load_explicit(&vm->last_activity_ms, memory_order_relaxed);
    uint64_t net_ms = atomic_load_explicit(&g_last_net_activity_ms, memory_order_relaxed);
    uint64_t last_ms = console_ms >= net_ms ? console_ms : net_ms;
    return now_ms >= last_ms ? (now_ms - last_ms) : 0;
}
