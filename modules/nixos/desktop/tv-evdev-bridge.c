#define _GNU_SOURCE

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1-client-protocol.h"
#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"

#define MAX_MATCHERS 64
#define MAX_CONFIG_FILES 8
#define MAX_DISABLED_IDS 128
#define MAX_DEVICES 64
#define MAX_PATH_LEN 512

struct matcher {
    bool has_id;
    bool has_name;
    bool has_uniq;
    bool has_vendor;
    bool has_product;
    bool has_phys;
    bool ignore;
    char id[128];
    char name[256];
    char uniq[256];
    char vendor[16];
    char product[16];
    char phys[256];
};

struct device_slot {
    int fd;
    char path[MAX_PATH_LEN];
};

struct bridge_state {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_seat *seat;
    struct zwlr_virtual_pointer_manager_v1 *pointer_mgr;
    struct zwp_virtual_keyboard_manager_v1 *keyboard_mgr;
    struct zwlr_virtual_pointer_v1 *pointer;
    struct zwp_virtual_keyboard_v1 *keyboard;

    struct xkb_context *xkb_ctx;
    struct xkb_keymap *xkb_keymap;
    struct xkb_state *xkb_state;

    struct matcher cli_matchers[MAX_MATCHERS];
    size_t cli_matcher_count;

    char config_files[MAX_CONFIG_FILES][MAX_PATH_LEN];
    size_t config_file_count;

    char disabled_files[MAX_CONFIG_FILES][MAX_PATH_LEN];
    size_t disabled_file_count;

    char disabled_ids[MAX_DISABLED_IDS][128];
    size_t disabled_id_count;

    struct matcher matchers[MAX_MATCHERS];
    size_t matcher_count;

    struct device_slot devices[MAX_DEVICES];
    size_t device_count;

    double pending_dx;
    double pending_dy;
    bool has_motion;
};

static volatile sig_atomic_t g_running = 1;
static volatile sig_atomic_t g_reload = 0;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static void handle_sighup(int sig) {
    (void)sig;
    g_reload = 1;
}

static uint32_t now_msec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)(ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL);
}

static char *trim_whitespace(char *s) {
    while (*s && isspace((unsigned char)*s)) {
        s++;
    }
    size_t len = strlen(s);
    while (len > 0 && isspace((unsigned char)s[len - 1])) {
        s[--len] = '\0';
    }
    return s;
}

static bool has_bit(const unsigned long *bits, int bit) {
    return (bits[bit / (8 * sizeof(unsigned long))] &
            (1UL << (bit % (8 * sizeof(unsigned long))))) != 0;
}

static bool is_pure_gamepad(int fd) {
    unsigned long key_bits[(KEY_MAX / (8 * sizeof(unsigned long))) + 1];
    unsigned long rel_bits[(REL_MAX / (8 * sizeof(unsigned long))) + 1];
    memset(key_bits, 0, sizeof(key_bits));
    memset(rel_bits, 0, sizeof(rel_bits));

    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(key_bits)), key_bits) < 0) {
        return false;
    }
    ioctl(fd, EVIOCGBIT(EV_REL, sizeof(rel_bits)), rel_bits);

    bool has_gamepad = has_bit(key_bits, BTN_GAMEPAD) || has_bit(key_bits, BTN_SOUTH) ||
                       has_bit(key_bits, BTN_JOYSTICK) || has_bit(key_bits, BTN_TRIGGER);
    if (!has_gamepad) {
        return false;
    }

    bool has_pointer = has_bit(rel_bits, REL_X) || has_bit(rel_bits, REL_Y) ||
                       has_bit(key_bits, BTN_LEFT);
    bool has_keyboard = has_bit(key_bits, KEY_A) || has_bit(key_bits, KEY_ENTER) ||
                        has_bit(key_bits, KEY_SPACE);
    return !has_pointer && !has_keyboard;
}

static bool has_avrcp(const char *name) {
    return strcasestr(name, "(AVRCP)") != NULL;
}

static void read_device_info(int fd, char *name, size_t name_sz, char *uniq, size_t uniq_sz,
                             char *vendor, size_t vendor_sz, char *product, size_t product_sz,
                             char *phys, size_t phys_sz) {
    name[0] = '\0';
    uniq[0] = '\0';
    vendor[0] = '\0';
    product[0] = '\0';
    phys[0] = '\0';

    ioctl(fd, EVIOCGNAME((int)(name_sz - 1)), name);
    name[name_sz - 1] = '\0';
    ioctl(fd, EVIOCGUNIQ((int)(uniq_sz - 1)), uniq);
    uniq[uniq_sz - 1] = '\0';
    ioctl(fd, EVIOCGPHYS((int)(phys_sz - 1)), phys);
    phys[phys_sz - 1] = '\0';

    struct input_id id;
    memset(&id, 0, sizeof(id));
    if (ioctl(fd, EVIOCGID, &id) == 0) {
        snprintf(vendor, vendor_sz, "%04x", id.vendor);
        snprintf(product, product_sz, "%04x", id.product);
    }
}

static bool matcher_matches(const struct matcher *m, const char *name, const char *uniq,
                            const char *vendor, const char *product, const char *phys) {
    bool any_field = false;
    if (m->has_name) {
        any_field = true;
        size_t len = strlen(m->name);
        if (!name || len == 0 || strncasecmp(name, m->name, len) != 0) {
            return false;
        }
    }
    if (m->has_uniq) {
        any_field = true;
        if (!uniq || uniq[0] == '\0' || strcasecmp(uniq, m->uniq) != 0) {
            return false;
        }
    }
    if (m->has_vendor) {
        any_field = true;
        if (!vendor || vendor[0] == '\0' || strcasecmp(vendor, m->vendor) != 0) {
            return false;
        }
    }
    if (m->has_product) {
        any_field = true;
        if (!product || product[0] == '\0' || strcasecmp(product, m->product) != 0) {
            return false;
        }
    }
    if (m->has_phys) {
        any_field = true;
        size_t len = strlen(m->phys);
        if (!phys || len == 0 || strncasecmp(phys, m->phys, len) != 0) {
            return false;
        }
    }
    return any_field;
}

static bool device_matches(const struct bridge_state *st, const char *name, const char *uniq,
                           const char *vendor, const char *product, const char *phys) {
    if (name && has_avrcp(name)) {
        return false;
    }
    for (size_t i = 0; i < st->matcher_count; i++) {
        const struct matcher *m = &st->matchers[i];
        if (matcher_matches(m, name, uniq, vendor, product, phys)) {
            return !m->ignore;
        }
    }
    return false;
}

static bool parse_rule_line(const char *raw_line, struct matcher *out) {
    char buf[1024];
    snprintf(buf, sizeof(buf), "%s", raw_line);
    char *line = trim_whitespace(buf);
    if (line[0] == '\0' || line[0] == '#') {
        return false;
    }

    memset(out, 0, sizeof(*out));
    char *saveptr = NULL;
    for (char *tok = strtok_r(line, ";", &saveptr); tok != NULL;
         tok = strtok_r(NULL, ";", &saveptr)) {
        char *pair = trim_whitespace(tok);
        if (pair[0] == '\0') {
            continue;
        }
        char *eq = strchr(pair, '=');
        if (!eq) {
            continue;
        }
        *eq = '\0';
        char *key = trim_whitespace(pair);
        char *val = trim_whitespace(eq + 1);
        if (val[0] == '\0') {
            continue;
        }

        if (strcmp(key, "id") == 0) {
            out->has_id = true;
            snprintf(out->id, sizeof(out->id), "%s", val);
        } else if (strcmp(key, "name") == 0) {
            out->has_name = true;
            snprintf(out->name, sizeof(out->name), "%s", val);
        } else if (strcmp(key, "uniq") == 0) {
            out->has_uniq = true;
            snprintf(out->uniq, sizeof(out->uniq), "%s", val);
        } else if (strcmp(key, "vendor") == 0) {
            out->has_vendor = true;
            snprintf(out->vendor, sizeof(out->vendor), "%s", val);
        } else if (strcmp(key, "product") == 0) {
            out->has_product = true;
            snprintf(out->product, sizeof(out->product), "%s", val);
        } else if (strcmp(key, "phys") == 0) {
            out->has_phys = true;
            snprintf(out->phys, sizeof(out->phys), "%s", val);
        } else if (strcmp(key, "mode") == 0) {
            if (strcmp(val, "ignore") == 0 || strcmp(val, "skip") == 0) {
                out->ignore = true;
            } else {
                out->ignore = false;
            }
        }
    }

    return out->has_name || out->has_uniq || out->has_vendor || out->has_product || out->has_phys;
}

static bool is_id_disabled(const struct bridge_state *st, const char *id) {
    if (!id || id[0] == '\0') {
        return false;
    }
    for (size_t i = 0; i < st->disabled_id_count; i++) {
        if (strcmp(st->disabled_ids[i], id) == 0) {
            return true;
        }
    }
    return false;
}

static void load_disabled_file(struct bridge_state *st, const char *path) {
    FILE *fp = fopen(path, "r");
    if (!fp) {
        if (errno != ENOENT) {
            fprintf(stderr, "tv-evdev-bridge: failed to open %s: %s\n", path, strerror(errno));
        }
        return;
    }

    char line[256];
    while (fgets(line, sizeof(line), fp) != NULL) {
        char *id = trim_whitespace(line);
        if (id[0] == '\0' || id[0] == '#') {
            continue;
        }
        if (st->disabled_id_count >= MAX_DISABLED_IDS) {
            break;
        }
        snprintf(st->disabled_ids[st->disabled_id_count++], 128, "%s", id);
    }

    fclose(fp);
}

static void load_config_file(struct bridge_state *st, const char *path) {
    FILE *fp = fopen(path, "r");
    if (!fp) {
        if (errno != ENOENT) {
            fprintf(stderr, "tv-evdev-bridge: failed to open %s: %s\n", path, strerror(errno));
        }
        return;
    }

    char line[1024];
    while (fgets(line, sizeof(line), fp) != NULL) {
        if (st->matcher_count >= MAX_MATCHERS) {
            fprintf(stderr, "tv-evdev-bridge: reached max rules (%d)\n", MAX_MATCHERS);
            break;
        }
        struct matcher m;
        if (parse_rule_line(line, &m)) {
            if (m.has_id && is_id_disabled(st, m.id)) {
                continue;
            }
            st->matchers[st->matcher_count++] = m;
        }
    }

    fclose(fp);
}

static void close_device_at(struct bridge_state *st, size_t idx);
static void scan_input_dir(struct bridge_state *st);

static void reload_rules(struct bridge_state *st, bool announce) {
    st->matcher_count = 0;
    st->disabled_id_count = 0;

    for (size_t i = 0; i < st->disabled_file_count; i++) {
        load_disabled_file(st, st->disabled_files[i]);
    }

    for (size_t i = 0; i < st->cli_matcher_count && st->matcher_count < MAX_MATCHERS; i++) {
        st->matchers[st->matcher_count++] = st->cli_matchers[i];
    }
    for (size_t i = 0; i < st->config_file_count; i++) {
        load_config_file(st, st->config_files[i]);
    }

    /* Release any currently grabbed devices that no longer match. */
    for (size_t i = st->device_count; i > 0; i--) {
        size_t idx = i - 1;
        char name[256], uniq[256], vendor[16], product[16], phys[256];
        read_device_info(st->devices[idx].fd, name, sizeof(name), uniq, sizeof(uniq),
                         vendor, sizeof(vendor), product, sizeof(product),
                         phys, sizeof(phys));
        if (!device_matches(st, name, uniq, vendor, product, phys) ||
            is_pure_gamepad(st->devices[idx].fd)) {
            close_device_at(st, idx);
        }
    }

    scan_input_dir(st);

    if (announce) {
        fprintf(stderr, "tv-evdev-bridge: reloaded rules (%zu rules, %zu grabbed)\n",
                st->matcher_count, st->device_count);
    }
}

static bool is_device_open(const struct bridge_state *st, const char *path) {
    for (size_t i = 0; i < st->device_count; i++) {
        if (strcmp(st->devices[i].path, path) == 0) {
            return true;
        }
    }
    return false;
}

static void close_device_at(struct bridge_state *st, size_t idx) {
    if (idx >= st->device_count) {
        return;
    }
    fprintf(stderr, "tv-evdev-bridge: released %s\n", st->devices[idx].path);
    close(st->devices[idx].fd);
    st->devices[idx] = st->devices[st->device_count - 1];
    st->device_count--;
}

static void try_open_device(struct bridge_state *st, const char *path) {
    if (st->device_count >= MAX_DEVICES || is_device_open(st, path)) {
        return;
    }

    int fd = -1;
    for (int attempt = 0; attempt < 10; attempt++) {
        fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd >= 0) {
            break;
        }
        if (errno != EACCES && errno != EPERM) {
            return;
        }
        /* Wait briefly for udev to finish applying uaccess ACLs. */
        struct timespec ts = {.tv_sec = 0, .tv_nsec = 50000000};
        nanosleep(&ts, NULL);
    }
    if (fd < 0) {
        return;
    }

    char name[256], uniq[256], vendor[16], product[16], phys[256];
    read_device_info(fd, name, sizeof(name), uniq, sizeof(uniq),
                     vendor, sizeof(vendor), product, sizeof(product),
                     phys, sizeof(phys));

    if (!device_matches(st, name, uniq, vendor, product, phys)) {
        close(fd);
        return;
    }

    if (is_pure_gamepad(fd)) {
        fprintf(stderr,
                "tv-evdev-bridge: skipping gamepad/joystick %s (name=\"%s\" id=%s:%s); not forwarded by Wayland virtual input\n",
                path, name, vendor, product);
        close(fd);
        return;
    }

    if (ioctl(fd, EVIOCGRAB, 1) < 0) {
        fprintf(stderr, "tv-evdev-bridge: failed to grab %s (%s): %s\n", path, name, strerror(errno));
        close(fd);
        return;
    }

    struct device_slot *slot = &st->devices[st->device_count++];
    slot->fd = fd;
    snprintf(slot->path, sizeof(slot->path), "%s", path);
    fprintf(stderr, "tv-evdev-bridge: grabbed %s (name=\"%s\" uniq=\"%s\" id=%s:%s phys=\"%s\")\n",
            path, name, uniq, vendor, product, phys);
}

static void scan_input_dir(struct bridge_state *st) {
    DIR *dir = opendir("/dev/input");
    if (!dir) {
        fprintf(stderr, "tv-evdev-bridge: opendir(/dev/input): %s\n", strerror(errno));
        return;
    }

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (strncmp(ent->d_name, "event", 5) != 0) {
            continue;
        }
        char path[MAX_PATH_LEN];
        int n = snprintf(path, sizeof(path), "/dev/input/%s", ent->d_name);
        if (n > 0 && (size_t)n < sizeof(path)) {
            try_open_device(st, path);
        }
    }

    closedir(dir);
}

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
    struct bridge_state *st = data;
    if (strcmp(interface, wl_seat_interface.name) == 0 && !st->seat) {
        uint32_t v = version < 7 ? version : 7;
        st->seat = wl_registry_bind(registry, name, &wl_seat_interface, v);
    } else if (strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name) == 0 &&
               !st->pointer_mgr) {
        uint32_t v = version < 2 ? version : 2;
        st->pointer_mgr =
            wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface, v);
    } else if (strcmp(interface, zwp_virtual_keyboard_manager_v1_interface.name) == 0 &&
               !st->keyboard_mgr) {
        st->keyboard_mgr =
            wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
    }
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_global_remove,
};

static bool setup_wayland(struct bridge_state *st) {
    st->display = wl_display_connect(NULL);
    if (!st->display) {
        fprintf(stderr, "tv-evdev-bridge: wl_display_connect failed\n");
        return false;
    }

    st->registry = wl_display_get_registry(st->display);
    wl_registry_add_listener(st->registry, &registry_listener, st);
    wl_display_roundtrip(st->display);

    if (!st->seat || !st->pointer_mgr || !st->keyboard_mgr) {
        fprintf(stderr,
                "tv-evdev-bridge: missing Wayland globals (seat=%p pointer_mgr=%p keyboard_mgr=%p)\n",
                (void *)st->seat, (void *)st->pointer_mgr, (void *)st->keyboard_mgr);
        return false;
    }

    st->pointer = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(st->pointer_mgr, st->seat);
    st->keyboard = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(st->keyboard_mgr, st->seat);
    if (!st->pointer || !st->keyboard) {
        fprintf(stderr, "tv-evdev-bridge: failed to create virtual input devices\n");
        return false;
    }

    st->xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!st->xkb_ctx) {
        fprintf(stderr, "tv-evdev-bridge: xkb_context_new failed\n");
        return false;
    }

    struct xkb_rule_names names = {
        .rules = "evdev",
        .model = "pc105",
        .layout = "us",
        .variant = "",
        .options = "",
    };
    st->xkb_keymap = xkb_keymap_new_from_names(st->xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!st->xkb_keymap) {
        fprintf(stderr, "tv-evdev-bridge: xkb_keymap_new_from_names failed\n");
        return false;
    }
    st->xkb_state = xkb_state_new(st->xkb_keymap);
    if (!st->xkb_state) {
        fprintf(stderr, "tv-evdev-bridge: xkb_state_new failed\n");
        return false;
    }

    char *keymap_str = xkb_keymap_get_as_string(st->xkb_keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (!keymap_str) {
        fprintf(stderr, "tv-evdev-bridge: xkb_keymap_get_as_string failed\n");
        return false;
    }

    size_t keymap_len = strlen(keymap_str) + 1;
    int keymap_fd = memfd_create("tv-evdev-keymap", MFD_CLOEXEC);
    if (keymap_fd < 0) {
        fprintf(stderr, "tv-evdev-bridge: memfd_create: %s\n", strerror(errno));
        free(keymap_str);
        return false;
    }

    ssize_t written = 0;
    while ((size_t)written < keymap_len) {
        ssize_t n = write(keymap_fd, keymap_str + written, keymap_len - (size_t)written);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            fprintf(stderr, "tv-evdev-bridge: write keymap: %s\n", strerror(errno));
            close(keymap_fd);
            free(keymap_str);
            return false;
        }
        written += n;
    }
    free(keymap_str);

    zwp_virtual_keyboard_v1_keymap(st->keyboard, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, keymap_fd,
                                   (uint32_t)keymap_len);
    close(keymap_fd);
    wl_display_flush(st->display);
    return true;
}

static void handle_evdev_event(struct bridge_state *st, const struct input_event *ev) {
    uint32_t time_ms = now_msec();

    switch (ev->type) {
    case EV_REL:
        if (ev->code == REL_X) {
            st->pending_dx += (double)ev->value;
            st->has_motion = true;
        } else if (ev->code == REL_Y) {
            st->pending_dy += (double)ev->value;
            st->has_motion = true;
        } else if (ev->code == REL_WHEEL) {
            wl_fixed_t val = wl_fixed_from_double(-(double)ev->value * 15.0);
            zwlr_virtual_pointer_v1_axis_discrete(st->pointer, time_ms,
                                                  WL_POINTER_AXIS_VERTICAL_SCROLL, val, -ev->value);
            zwlr_virtual_pointer_v1_frame(st->pointer);
        } else if (ev->code == REL_HWHEEL) {
            wl_fixed_t val = wl_fixed_from_double((double)ev->value * 15.0);
            zwlr_virtual_pointer_v1_axis_discrete(st->pointer, time_ms,
                                                  WL_POINTER_AXIS_HORIZONTAL_SCROLL, val, ev->value);
            zwlr_virtual_pointer_v1_frame(st->pointer);
        }
        break;

    case EV_KEY:
        if (ev->code >= BTN_LEFT && ev->code <= BTN_TASK) {
            uint32_t state = ev->value ? WL_POINTER_BUTTON_STATE_PRESSED
                                       : WL_POINTER_BUTTON_STATE_RELEASED;
            zwlr_virtual_pointer_v1_button(st->pointer, time_ms, ev->code, state);
            zwlr_virtual_pointer_v1_frame(st->pointer);
        } else if ((ev->code < 0x100 || ev->code >= 0x120) && ev->value != 2) {
            uint32_t key_state = ev->value ? WL_KEYBOARD_KEY_STATE_PRESSED
                                           : WL_KEYBOARD_KEY_STATE_RELEASED;
            zwp_virtual_keyboard_v1_key(st->keyboard, time_ms, ev->code, key_state);
            xkb_state_update_key(st->xkb_state, ev->code + 8,
                                 ev->value ? XKB_KEY_DOWN : XKB_KEY_UP);
            zwp_virtual_keyboard_v1_modifiers(
                st->keyboard,
                xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_DEPRESSED),
                xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_LATCHED),
                xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_LOCKED),
                xkb_state_serialize_layout(st->xkb_state, XKB_STATE_LAYOUT_EFFECTIVE));
        }
        break;

    case EV_SYN:
        if (ev->code == SYN_REPORT && st->has_motion) {
            zwlr_virtual_pointer_v1_motion(st->pointer, time_ms,
                                           wl_fixed_from_double(st->pending_dx),
                                           wl_fixed_from_double(st->pending_dy));
            zwlr_virtual_pointer_v1_frame(st->pointer);
            st->pending_dx = 0.0;
            st->pending_dy = 0.0;
            st->has_motion = false;
        }
        break;

    default:
        break;
    }
}

static void handle_inotify(struct bridge_state *st, int inotify_fd) {
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    for (;;) {
        ssize_t len = read(inotify_fd, buf, sizeof(buf));
        if (len <= 0) {
            break;
        }
        for (char *ptr = buf; ptr < buf + len;) {
            struct inotify_event *ev = (struct inotify_event *)ptr;
            if (ev->len > 0 && strncmp(ev->name, "event", 5) == 0) {
                char path[MAX_PATH_LEN];
                int n = snprintf(path, sizeof(path), "/dev/input/%s", ev->name);
                if (n > 0 && (size_t)n < sizeof(path)) {
                    try_open_device(st, path);
                }
            }
            ptr += sizeof(struct inotify_event) + ev->len;
        }
    }
}

static void usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [-config <file>]... [-disabled <file>]... [-name <prefix>]... [-uniq <mac>]...\n",
            prog);
}

int main(int argc, char **argv) {
    struct bridge_state st;
    memset(&st, 0, sizeof(st));

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-name") == 0 && i + 1 < argc) {
            if (st.cli_matcher_count >= MAX_MATCHERS) {
                fprintf(stderr, "tv-evdev-bridge: too many matchers\n");
                return 1;
            }
            struct matcher *m = &st.cli_matchers[st.cli_matcher_count++];
            m->has_name = true;
            snprintf(m->name, sizeof(m->name), "%s", argv[++i]);
        } else if (strcmp(argv[i], "-uniq") == 0 && i + 1 < argc) {
            if (st.cli_matcher_count >= MAX_MATCHERS) {
                fprintf(stderr, "tv-evdev-bridge: too many matchers\n");
                return 1;
            }
            struct matcher *m = &st.cli_matchers[st.cli_matcher_count++];
            m->has_uniq = true;
            snprintf(m->uniq, sizeof(m->uniq), "%s", argv[++i]);
        } else if (strcmp(argv[i], "-config") == 0 && i + 1 < argc) {
            if (st.config_file_count >= MAX_CONFIG_FILES) {
                fprintf(stderr, "tv-evdev-bridge: too many config files\n");
                return 1;
            }
            snprintf(st.config_files[st.config_file_count++], MAX_PATH_LEN, "%s", argv[++i]);
        } else if (strcmp(argv[i], "-disabled") == 0 && i + 1 < argc) {
            if (st.disabled_file_count >= MAX_CONFIG_FILES) {
                fprintf(stderr, "tv-evdev-bridge: too many disabled files\n");
                return 1;
            }
            snprintf(st.disabled_files[st.disabled_file_count++], MAX_PATH_LEN, "%s", argv[++i]);
        } else {
            usage(argv[0]);
            return 1;
        }
    }

    if (st.cli_matcher_count == 0 && st.config_file_count == 0) {
        usage(argv[0]);
        return 1;
    }

    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);
    signal(SIGHUP, handle_sighup);

    if (!setup_wayland(&st)) {
        return 1;
    }

    int inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (inotify_fd >= 0) {
        if (inotify_add_watch(inotify_fd, "/dev/input", IN_CREATE | IN_ATTRIB) < 0) {
            fprintf(stderr, "tv-evdev-bridge: inotify_add_watch: %s\n", strerror(errno));
            close(inotify_fd);
            inotify_fd = -1;
        }
    }

    reload_rules(&st, true);

    int wl_fd = wl_display_get_fd(st.display);

    while (g_running) {
        if (g_reload) {
            g_reload = 0;
            reload_rules(&st, true);
        }

        struct pollfd fds[MAX_DEVICES + 2];
        memset(fds, 0, sizeof(fds));
        size_t nfds = 0;

        fds[nfds].fd = wl_fd;
        fds[nfds].events = POLLIN;
        nfds++;

        int inotify_idx = -1;
        if (inotify_fd >= 0) {
            inotify_idx = (int)nfds;
            fds[nfds].fd = inotify_fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }

        size_t dev_start = nfds;
        for (size_t i = 0; i < st.device_count; i++) {
            fds[nfds].fd = st.devices[i].fd;
            fds[nfds].events = POLLIN;
            nfds++;
        }

        wl_display_flush(st.display);

        int ret = poll(fds, (nfds_t)nfds, -1);
        if (ret < 0) {
            if (errno == EINTR) {
                continue;
            }
            fprintf(stderr, "tv-evdev-bridge: poll: %s\n", strerror(errno));
            break;
        }

        if (fds[0].revents & (POLLERR | POLLHUP)) {
            fprintf(stderr, "tv-evdev-bridge: Wayland display disconnected\n");
            break;
        }
        if (fds[0].revents & POLLIN) {
            if (wl_display_dispatch(st.display) < 0) {
                fprintf(stderr, "tv-evdev-bridge: wl_display_dispatch failed\n");
                break;
            }
        }

        for (size_t i = st.device_count; i > 0; i--) {
            size_t idx = i - 1;
            short rev = fds[dev_start + idx].revents;
            if (rev & (POLLHUP | POLLERR | POLLNVAL)) {
                close_device_at(&st, idx);
                continue;
            }
            if (!(rev & POLLIN)) {
                continue;
            }
            bool disconnected = false;
            struct input_event evs[32];
            for (;;) {
                ssize_t n = read(st.devices[idx].fd, evs, sizeof(evs));
                if (n < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break;
                    }
                    if (errno == EINTR) {
                        continue;
                    }
                    disconnected = true;
                    break;
                }
                if (n == 0) {
                    disconnected = true;
                    break;
                }
                size_t count = (size_t)n / sizeof(struct input_event);
                for (size_t j = 0; j < count; j++) {
                    handle_evdev_event(&st, &evs[j]);
                }
            }
            if (disconnected) {
                close_device_at(&st, idx);
            }
        }

        if (inotify_idx >= 0 && (fds[inotify_idx].revents & POLLIN)) {
            handle_inotify(&st, inotify_fd);
        }
    }

    while (st.device_count > 0) {
        close_device_at(&st, st.device_count - 1);
    }
    if (inotify_fd >= 0) {
        close(inotify_fd);
    }
    if (st.xkb_state) {
        xkb_state_unref(st.xkb_state);
    }
    if (st.xkb_keymap) {
        xkb_keymap_unref(st.xkb_keymap);
    }
    if (st.xkb_ctx) {
        xkb_context_unref(st.xkb_ctx);
    }
    if (st.pointer) {
        zwlr_virtual_pointer_v1_destroy(st.pointer);
    }
    if (st.keyboard) {
        zwp_virtual_keyboard_v1_destroy(st.keyboard);
    }
    if (st.pointer_mgr) {
        zwlr_virtual_pointer_manager_v1_destroy(st.pointer_mgr);
    }
    if (st.keyboard_mgr) {
        zwp_virtual_keyboard_manager_v1_destroy(st.keyboard_mgr);
    }
    if (st.seat) {
        wl_seat_destroy(st.seat);
    }
    if (st.registry) {
        wl_registry_destroy(st.registry);
    }
    if (st.display) {
        wl_display_disconnect(st.display);
    }

    return 0;
}
