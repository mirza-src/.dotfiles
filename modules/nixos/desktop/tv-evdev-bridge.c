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

#define MAX_MATCHERS 32
#define MAX_DEVICES 64
#define MAX_PATH_LEN 512

struct matcher {
    bool is_uniq;
    char value[256];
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

    struct matcher matchers[MAX_MATCHERS];
    size_t matcher_count;

    struct device_slot devices[MAX_DEVICES];
    size_t device_count;

    double pending_dx;
    double pending_dy;
    bool has_motion;
};

static volatile sig_atomic_t g_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static uint32_t now_msec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)(ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL);
}

static bool has_avrcp(const char *name) {
    return strcasestr(name, "(AVRCP)") != NULL;
}

static bool device_matches(const struct bridge_state *st, const char *name, const char *uniq) {
    if (name && has_avrcp(name)) {
        return false;
    }
    for (size_t i = 0; i < st->matcher_count; i++) {
        const struct matcher *m = &st->matchers[i];
        if (m->is_uniq) {
            if (uniq && uniq[0] != '\0' && strcasecmp(uniq, m->value) == 0) {
                return true;
            }
        } else {
            size_t len = strlen(m->value);
            if (name && len > 0 && strncasecmp(name, m->value, len) == 0) {
                return true;
            }
        }
    }
    return false;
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

    char name[256] = {0};
    char uniq[256] = {0};
    ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name);
    ioctl(fd, EVIOCGUNIQ(sizeof(uniq) - 1), uniq);

    if (!device_matches(st, name, uniq)) {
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
    fprintf(stderr, "tv-evdev-bridge: grabbed %s (name=\"%s\" uniq=\"%s\")\n", path, name, uniq);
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
    fprintf(stderr, "Usage: %s [-name <prefix>]... [-uniq <mac>]...\n", prog);
}

int main(int argc, char **argv) {
    struct bridge_state st;
    memset(&st, 0, sizeof(st));

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-name") == 0 && i + 1 < argc) {
            if (st.matcher_count >= MAX_MATCHERS) {
                fprintf(stderr, "tv-evdev-bridge: too many matchers\n");
                return 1;
            }
            struct matcher *m = &st.matchers[st.matcher_count++];
            m->is_uniq = false;
            snprintf(m->value, sizeof(m->value), "%s", argv[++i]);
        } else if (strcmp(argv[i], "-uniq") == 0 && i + 1 < argc) {
            if (st.matcher_count >= MAX_MATCHERS) {
                fprintf(stderr, "tv-evdev-bridge: too many matchers\n");
                return 1;
            }
            struct matcher *m = &st.matchers[st.matcher_count++];
            m->is_uniq = true;
            snprintf(m->value, sizeof(m->value), "%s", argv[++i]);
        } else {
            usage(argv[0]);
            return 1;
        }
    }

    if (st.matcher_count == 0) {
        usage(argv[0]);
        return 1;
    }

    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);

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

    scan_input_dir(&st);

    int wl_fd = wl_display_get_fd(st.display);

    while (g_running) {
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
