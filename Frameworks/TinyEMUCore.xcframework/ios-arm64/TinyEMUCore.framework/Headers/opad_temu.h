#ifndef OPAD_TEMU_H
#define OPAD_TEMU_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct opad_temu opad_temu_t;

typedef struct {
    /* Path to RISC-V OpenSBI / BBL bootloader binary (required). */
    const char *bios_path;
    /* Path to uncompressed RISC-V 64-bit Linux Image (optional if embedded in bios/bbl). */
    const char *kernel_path;
    /* Optional initramfs / initrd archive path. */
    const char *initrd_path;
    /* Optional persistent ext4/raw disk image mounted as /dev/vda. */
    const char *disk_path;
    bool disk_readonly;
    /* Optional host directory exposed via virtio-9p (sandboxed strictly inside this directory). */
    const char *shared_dir_path;
    /* 9p mount tag (defaults to "/dev/root" matching opad-init). */
    const char *shared_tag;
    /* Kernel command line (host opad_epoch & CSPRNG opad_seed appended automatically if absent). */
    const char *cmdline;
    /* Guest RAM in MiB (default 512, clamped to 64..1024). */
    uint32_t ram_mb;
    /* Enable user-space slirp NAT networking (virtio-net). */
    bool enable_net;
    /* Optional loopback TCP host->guest forward (0 disables). */
    uint16_t hostfwd_host_port;
    uint16_t hostfwd_guest_port;
    /* Initial virtio-console dimensions. */
    int initial_cols;
    int initial_rows;
} opad_temu_config_t;

typedef struct {
    void *ctx;
    void (*on_stdout)(void *ctx, const uint8_t *bytes, size_t len);
    void (*on_exit)(void *ctx, int exit_code, const char *error_message);
} opad_temu_callbacks_t;

/* Starts a headless riscv64 TinyEMU instance on a dedicated background pthread.
 * Returns NULL and writes a human-readable message into err_buf on startup failure. */
opad_temu_t *opad_temu_start(
    const opad_temu_config_t *cfg,
    const opad_temu_callbacks_t *cb,
    char *err_buf,
    size_t err_cap
);

/* Writes UTF-8 / raw VT100 input bytes to the guest virtio-console (non-blocking). */
int opad_temu_write_stdin(opad_temu_t *vm, const uint8_t *bytes, size_t len);

/* Sends a virtio-console resize event (cols x rows). */
void opad_temu_resize(opad_temu_t *vm, int cols, int rows);

/* Suspends guest CPU execution cleanly (0% CPU when iOS app backgrounds). */
void opad_temu_pause(opad_temu_t *vm);

/* Resumes a paused guest CPU. */
void opad_temu_resume(opad_temu_t *vm);

/* Stops the VM thread, joins cleanly, and frees 100% of guest RAM and devices. */
void opad_temu_stop(opad_temu_t *vm);

/* Returns true while the VM thread is alive. */
bool opad_temu_is_running(opad_temu_t *vm);

/* Returns monotonic milliseconds since the last guest console or network packet activity. */
uint64_t opad_temu_idle_ms(opad_temu_t *vm);

#ifdef __cplusplus
}
#endif

#endif /* OPAD_TEMU_H */
