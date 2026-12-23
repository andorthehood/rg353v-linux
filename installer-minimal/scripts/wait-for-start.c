#define _POSIX_C_SOURCE 200809L

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/input.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define BITS_PER_WORD (sizeof(unsigned long) * CHAR_BIT)
#define KEY_BITMAP_WORDS (KEY_MAX / BITS_PER_WORD + 1)

enum press_state {
    WAIT_INITIAL_RELEASE,
    WAIT_PRESS,
    WAIT_FINAL_RELEASE,
};

static bool key_bit_is_set(const unsigned long *bitmap, unsigned int code)
{
    return (bitmap[code / BITS_PER_WORD] &
            (1UL << (code % BITS_PER_WORD))) != 0;
}

static bool is_event_name(const char *name)
{
    if (strncmp(name, "event", 5) != 0 || name[5] == '\0')
        return false;

    return strspn(name + 5, "0123456789") == strlen(name + 5);
}

static int find_start_device(void)
{
    DIR *directory = opendir("/dev/input");
    if (!directory)
        return -1;

    int start_device = -1;
    struct dirent *entry;
    while ((entry = readdir(directory)) != NULL) {
        if (!is_event_name(entry->d_name))
            continue;

        char path[512];
        int length = snprintf(path, sizeof(path), "/dev/input/%s",
                              entry->d_name);
        if (length < 0 || (size_t)length >= sizeof(path))
            continue;

        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0)
            continue;

        char name[256] = {0};
        unsigned long keys[KEY_BITMAP_WORDS] = {0};
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) >= 0 &&
            strcmp(name, "gpio-keys-control") == 0 &&
            ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) >= 0 &&
            key_bit_is_set(keys, BTN_START)) {
            start_device = fd;
            break;
        }
        close(fd);
    }

    closedir(directory);
    return start_device;
}

static int wait_for_device(void)
{
    struct timespec deadline;
    if (clock_gettime(CLOCK_MONOTONIC, &deadline) < 0) {
        perror("Cannot establish input device timeout");
        return -1;
    }
    deadline.tv_sec += 20;

    for (;;) {
        struct timespec now;
        if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) {
            perror("Cannot check input device timeout");
            return -1;
        }
        if (now.tv_sec > deadline.tv_sec ||
            (now.tv_sec == deadline.tv_sec && now.tv_nsec >= deadline.tv_nsec))
            break;

        int fd = find_start_device();
        if (fd >= 0)
            return fd;

        struct timespec pause = { .tv_sec = 0, .tv_nsec = 100000000 };
        while (nanosleep(&pause, &pause) < 0) {
            if (errno != EINTR) {
                perror("Cannot wait for input device");
                return -1;
            }
        }
    }

    fprintf(stderr, "Cannot find the RG353V START button input device "
                    "(gpio-keys-control) after 20 seconds.\n");
    return -1;
}

static int read_press_state(int fd, enum press_state *state)
{
    unsigned long keys[KEY_BITMAP_WORDS] = {0};
    if (ioctl(fd, EVIOCGKEY(sizeof(keys)), keys) < 0) {
        perror("Cannot read START button state");
        return -1;
    }

    *state = key_bit_is_set(keys, BTN_START) ? WAIT_INITIAL_RELEASE : WAIT_PRESS;
    return 0;
}

static bool update_press_state(enum press_state *state,
                               const struct input_event *event)
{
    if (event->type != EV_KEY || event->code != BTN_START)
        return false;

    if (event->value == 0) {
        if (*state == WAIT_FINAL_RELEASE)
            return true;
        *state = WAIT_PRESS;
    } else if (event->value == 1 && *state == WAIT_PRESS) {
        *state = WAIT_FINAL_RELEASE;
    }

    return false;
}

static int wait_for_fresh_press(int fd)
{
    enum press_state state;
    if (read_press_state(fd, &state) < 0)
        return 1;

    bool dropped = false;
    for (;;) {
        struct input_event event;
        ssize_t bytes = read(fd, &event, sizeof(event));
        if (bytes < 0 && errno == EINTR)
            continue;
        if (bytes < 0) {
            perror("Cannot read START button event");
            return 1;
        }
        if ((size_t)bytes != sizeof(event)) {
            fprintf(stderr, "Incomplete START button input event.\n");
            return 1;
        }

        if (event.type == EV_SYN && event.code == SYN_DROPPED) {
            dropped = true;
            continue;
        }
        if (dropped) {
            if (event.type == EV_SYN && event.code == SYN_REPORT) {
                if (read_press_state(fd, &state) < 0)
                    return 1;
                dropped = false;
            }
            continue;
        }

        if (update_press_state(&state, &event))
            return 0;
    }
}

int main(void)
{
    int fd = wait_for_device();
    if (fd < 0)
        return 1;

    int result = wait_for_fresh_press(fd);
    close(fd);
    return result;
}
