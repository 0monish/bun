#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

/* Local probe only. No request or response contents are collected. */
static ssize_t observed(const char *op, int fd, ssize_t result) {
    int saved = errno;
    struct sockaddr_in src = {0}, dst = {0};
    socklen_t slen = sizeof(src), dlen = sizeof(dst);
    if (!getsockname(fd, (struct sockaddr *)&src, &slen) &&
        !getpeername(fd, (struct sockaddr *)&dst, &dlen) &&
        src.sin_family == AF_INET && dst.sin_family == AF_INET &&
        src.sin_addr.s_addr == htonl(INADDR_LOOPBACK) &&
        dst.sin_addr.s_addr == htonl(INADDR_LOOPBACK)) {
        char line[100];
        int n = snprintf(line, sizeof(line), "B50918_SEND %u %u %s %zd\n",
                         ntohs(src.sin_port), ntohs(dst.sin_port), op, result);
        if (n <= 0 || (size_t)n >= sizeof(line)) _exit(125);
        ssize_t written;
        do {
            written = write(STDERR_FILENO, line, (size_t)n);
        } while (written == -1 && errno == EINTR);
        if (written != (ssize_t)n) _exit(125);
    }
    errno = saved;
    return result;
}
ssize_t send(int fd, const void *p, size_t n, int f) {
    static ssize_t (*next)(int, const void *, size_t, int);
    if (!next) next = dlsym(RTLD_NEXT, "send");
    return observed("send", fd, next(fd, p, n, f));
}
ssize_t sendto(int fd, const void *p, size_t n, int f, const struct sockaddr *a, socklen_t l) {
    static ssize_t (*next)(int, const void *, size_t, int, const struct sockaddr *, socklen_t);
    if (!next) next = dlsym(RTLD_NEXT, "sendto");
    return observed("sendto", fd, next(fd, p, n, f, a, l));
}
ssize_t sendmsg(int fd, const struct msghdr *m, int f) {
    static ssize_t (*next)(int, const struct msghdr *, int);
    if (!next) next = dlsym(RTLD_NEXT, "sendmsg");
    return observed("sendmsg", fd, next(fd, m, f));
}
ssize_t writev(int fd, const struct iovec *v, int n) {
    static ssize_t (*next)(int, const struct iovec *, int);
    if (!next) next = dlsym(RTLD_NEXT, "writev");
    return observed("writev", fd, next(fd, v, n));
}
