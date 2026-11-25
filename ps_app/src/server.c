#define _GNU_SOURCE

#include "capture.h"
#include "protocol.h"

#include <errno.h>
#include <getopt.h>
#include <limits.h>
#include <netdb.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define NS_PER_SECOND INT64_C(1000000000)
#define NS_PER_MILLISECOND INT64_C(1000000)

enum { LISTEN_BACKLOG = 16 };

struct config {
    const char *host;
    const char *port;
    struct capture_source capture;
    int capture_timeout_ms;
    int timeout;
};

struct server {
    struct config config;
    uint8_t *image;
    uint32_t image_length;
    uint64_t capture_id;
};

static volatile sig_atomic_t stopping;
static sigset_t wait_mask;

static void stop_server(int signal_number)
{
    (void)signal_number;
    stopping = 1;
}

static int setup_signals(void)
{
    sigset_t blocked;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGINT);
    sigaddset(&blocked, SIGTERM);
    if (sigprocmask(SIG_BLOCK, &blocked, &wait_mask) < 0) {
        return -1;
    }
    sigdelset(&wait_mask, SIGINT);
    sigdelset(&wait_mask, SIGTERM);

    struct sigaction action = {.sa_handler = stop_server};
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGINT, &action, NULL) < 0 ||
        sigaction(SIGTERM, &action, NULL) < 0) {
        return -1;
    }
    action.sa_handler = SIG_IGN;
    return sigaction(SIGPIPE, &action, NULL);
}

static void usage(FILE *stream, const char *program)
{
    fprintf(stream, "Usage: %s [--host HOST] [--port 0..65535] "
                    "[--width 1..2048] [--height 1..2048] [--timeout SECONDS]\n"
                    "       [--capture-timeout-ms MS] [--replay-left PGM --replay-right PGM]\n",
            program);
}

static long parse_number(const char *text, long minimum, long maximum)
{
    if (*text == '\0' || text[strspn(text, "0123456789")] != '\0') {
        return -1;
    }
    errno = 0;
    long value = strtol(text, NULL, 10);
    return errno == 0 && value >= minimum && value <= maximum ? value : -1;
}

static int parse_options(int argc, char **argv, struct config *config)
{
    enum { OPTION_HELP = 256, OPTION_REPLAY_LEFT, OPTION_REPLAY_RIGHT, OPTION_CAPTURE_TIMEOUT };
    static const struct option options[] = {
        {"host", required_argument, NULL, 'H'},
        {"port", required_argument, NULL, 'p'},
        {"width", required_argument, NULL, 'w'},
        {"height", required_argument, NULL, 'h'},
        {"timeout", required_argument, NULL, 't'},
        {"capture-timeout-ms", required_argument, NULL, OPTION_CAPTURE_TIMEOUT},
        {"replay-left", required_argument, NULL, OPTION_REPLAY_LEFT},
        {"replay-right", required_argument, NULL, OPTION_REPLAY_RIGHT},
        {"help", no_argument, NULL, OPTION_HELP},
        {NULL, 0, NULL, 0}
    };
    int option;
    while ((option = getopt_long(argc, argv, "", options, NULL)) != -1) {
        long value;
        switch (option) {
        case 'H':
            if (*optarg == '\0') return -1;
            config->host = optarg;
            break;
        case 'p':
            if (parse_number(optarg, 0, 65535) < 0) return -1;
            config->port = optarg;
            break;
        case 'w':
        case 'h':
            value = parse_number(optarg, 1, MAX_DIMENSION);
            if (value < 0) return -1;
            if (option == 'w') config->capture.width = (uint16_t)value;
            else config->capture.height = (uint16_t)value;
            break;
        case 't':
            value = parse_number(optarg, 1, INT_MAX);
            if (value < 0) return -1;
            config->timeout = (int)value;
            break;
        case OPTION_CAPTURE_TIMEOUT:
            value = parse_number(optarg, 1, INT_MAX);
            if (value < 0) return -1;
            config->capture_timeout_ms = (int)value;
            break;
        case OPTION_REPLAY_LEFT:
        case OPTION_REPLAY_RIGHT:
            if (*optarg == '\0') return -1;
            config->capture.replay_paths[option == OPTION_REPLAY_RIGHT] = optarg;
            break;
        case OPTION_HELP:
            return 1;
        default:
            return -1;
        }
    }
    if ((config->capture.replay_paths[0] == NULL) != (config->capture.replay_paths[1] == NULL)) {
        return -1;
    }
    return optind == argc ? 0 : -1;
}

static int open_listener(const struct config *config)
{
    struct addrinfo hints = {
        .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM,
        .ai_protocol = IPPROTO_TCP, .ai_flags = AI_NUMERICSERV
    };
    struct addrinfo *addresses;
    int result = getaddrinfo(config->host, config->port, &hints, &addresses);
    if (result != 0) {
        fprintf(stderr, "getaddrinfo: %s\n", gai_strerror(result));
        return -1;
    }

    int listener = -1;
    int last_error = EADDRNOTAVAIL;
    for (struct addrinfo *address = addresses; address; address = address->ai_next) {
        listener = socket(address->ai_family,
                          address->ai_socktype | SOCK_NONBLOCK | SOCK_CLOEXEC,
                          address->ai_protocol);
        if (listener < 0) {
            last_error = errno;
            continue;
        }
        int reuse = 1;
        if (setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse)) == 0 &&
            bind(listener, address->ai_addr, address->ai_addrlen) == 0 &&
            listen(listener, LISTEN_BACKLOG) == 0) {
            break;
        }
        last_error = errno;
        close(listener);
        listener = -1;
    }
    freeaddrinfo(addresses);
    if (listener < 0) {
        errno = last_error;
        perror("listen");
    }
    return listener;
}

static int announce_listener(int listener)
{
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    if (getsockname(listener, (struct sockaddr *)&address, &length) < 0) {
        perror("getsockname");
        return -1;
    }
    char host[NI_MAXHOST];
    char port[NI_MAXSERV];
    int result = getnameinfo((struct sockaddr *)&address, length, host, sizeof(host),
                             port, sizeof(port), NI_NUMERICHOST | NI_NUMERICSERV);
    if (result != 0) {
        fprintf(stderr, "getnameinfo: %s\n", gai_strerror(result));
        return -1;
    }
    const char *format = address.ss_family == AF_INET6 ? "LISTEN [%s]:%s\n" : "LISTEN %s:%s\n";
    if (printf(format, host, port) < 0 || fflush(stdout) == EOF) {
        perror("announce listener");
        return -1;
    }
    return 0;
}

static int wait_socket(int socket_fd, short events, int64_t deadline)
{
    struct pollfd descriptor = {.fd = socket_fd, .events = events};
    while (!stopping) {
        struct timespec remaining;
        struct timespec *timeout = NULL;
        if (deadline != 0) {
            int64_t now = monotonic_ns();
            if (now < 0) return -1;
            if (now >= deadline) return 0;
            int64_t delta = deadline - now;
            remaining.tv_sec = (time_t)(delta / NS_PER_SECOND);
            remaining.tv_nsec = (long)(delta % NS_PER_SECOND);
            timeout = &remaining;
        }
        int result = ppoll(&descriptor, 1, timeout, &wait_mask);
        if (result >= 0 || errno != EINTR) {
            return stopping ? 0 : result;
        }
    }
    return 0;
}

static int transfer(int socket_fd, const void *outgoing, void *incoming,
                    size_t length, int64_t deadline)
{
    const uint8_t *source = outgoing;
    uint8_t *destination = incoming;
    size_t offset = 0;
    while (offset < length) {
        if (wait_socket(socket_fd, source ? POLLOUT : POLLIN, deadline) <= 0) {
            return -1;
        }
        ssize_t count = source ? send(socket_fd, source + offset, length - offset, 0)
                               : recv(socket_fd, destination + offset, length - offset, 0);
        if (count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) {
            continue;
        }
        if (count <= 0) return -1;
        offset += (size_t)count;
    }
    return 0;
}

static int send_frame(int socket_fd, int timeout, uint8_t type, uint32_t request_id,
                      uint64_t capture_id, uint64_t timestamp,
                      const void *payload, uint32_t length)
{
    uint8_t header[HEADER_SIZE];
    encode_response(header, type, request_id, capture_id, timestamp, payload, length);
    int64_t now = monotonic_ns();
    if (now < 0) return -1;
    int64_t deadline = now + timeout * NS_PER_SECOND;
    if (transfer(socket_fd, header, NULL, sizeof(header), deadline) < 0) {
        return -1;
    }
    return transfer(socket_fd, payload, NULL, length, deadline);
}

static int unix_timestamp_ns(uint64_t *timestamp)
{
    struct timespec now;
    if (clock_gettime(CLOCK_REALTIME, &now) < 0) return -1;
    *timestamp = (uint64_t)now.tv_sec * NS_PER_SECOND + (uint64_t)now.tv_nsec;
    return 0;
}

static int send_capture_error(int socket_fd, int timeout, uint32_t request_id,
                              enum capture_result result)
{
    const char *json;
    switch (result) {
    case CAPTURE_TIMEOUT: json = "{\"code\":\"CAPTURE_TIMEOUT\"}"; break;
    case CAPTURE_SHORT_FRAME: json = "{\"code\":\"CAPTURE_SHORT_FRAME\"}"; break;
    case CAPTURE_INCOMPLETE: json = "{\"code\":\"CAPTURE_INCOMPLETE\"}"; break;
    default: json = "{\"code\":\"CAPTURE_FAILED\"}"; break;
    }
    uint64_t timestamp;
    if (unix_timestamp_ns(&timestamp) < 0) return -1;
    return send_frame(socket_fd, timeout, ERROR, request_id, 0, timestamp,
                      json, (uint32_t)strlen(json));
}

static int send_capture(struct server *server, int socket_fd, uint32_t request_id)
{
    uint64_t capture_id = server->capture_id + 1;
    if (capture_id == 0) capture_id = 1;
    server->capture_id = capture_id;
    int timeout = server->config.timeout;
    uint8_t *images[] = {server->image, server->image + server->image_length};
    uint8_t *pixels[] = {images[0] + IMAGE_METADATA_SIZE, images[1] + IMAGE_METADATA_SIZE};
    int64_t now = monotonic_ns();
    if (now < 0) return send_capture_error(socket_fd, timeout, request_id, CAPTURE_FAILED);
    int64_t deadline = now + server->config.capture_timeout_ms * NS_PER_MILLISECOND;
    const struct capture_source *source = &server->config.capture;
    enum capture_result result = capture_pair(source, capture_id, deadline, pixels);
    if (result != CAPTURE_OK) return send_capture_error(socket_fd, timeout, request_id, result);

    uint64_t timestamp;
    if (unix_timestamp_ns(&timestamp) < 0) return -1;
    if (send_frame(socket_fd, timeout, ACK, request_id, capture_id, timestamp, NULL, 0) < 0) {
        return -1;
    }
    for (uint8_t side = 0; side < 2; ++side) {
        encode_image_metadata(images[side], source->width, source->height, side);
        uint8_t type = side == 0 ? LEFT : RIGHT;
        if (send_frame(socket_fd, timeout, type, request_id, capture_id, timestamp,
                       images[side], server->image_length) < 0) {
            return -1;
        }
    }
    return send_frame(socket_fd, timeout, DONE, request_id, capture_id, timestamp, NULL, 0);
}

static int dispatch(struct server *server, int socket_fd, const struct request *request)
{
    uint8_t type;
    const char *json = NULL;
    int replay = server->config.capture.replay_paths[0] != NULL;
    switch (request->type) {
    case HELLO:
        type = HELLO_REPLY;
        json = replay ? "{\"version\":\"0.1\",\"mode\":\"replay\"}"
                      : "{\"version\":\"0.1\",\"mode\":\"mock\"}";
        break;
    case GET_STATUS:
        type = STATUS;
        json = replay ? "{\"state\":\"idle\",\"mode\":\"replay\",\"hardware_ready\":false}"
                      : "{\"state\":\"idle\",\"mode\":\"mock\",\"hardware_ready\":false}";
        break;
    case CAPTURE:
        return send_capture(server, socket_fd, request->id);
    case PING:
        type = PONG;
        break;
    case REAL_CAPTURE:
        type = ERROR;
        json = "{\"code\":\"HARDWARE_NOT_READY\"}";
        break;
    default:
        type = ERROR;
        json = "{\"code\":\"UNSUPPORTED_COMMAND\"}";
        break;
    }
    uint64_t timestamp;
    if (unix_timestamp_ns(&timestamp) < 0) return -1;
    return send_frame(socket_fd, server->config.timeout, type, request->id, 0, timestamp,
                      json, json ? (uint32_t)strlen(json) : 0);
}

static void serve_client(struct server *server, int socket_fd)
{
    uint8_t header[HEADER_SIZE];
    struct request request;
    while (!stopping) {
        int64_t now = monotonic_ns();
        if (now < 0 ||
            transfer(socket_fd, NULL, header, sizeof(header),
                     now + server->config.timeout * NS_PER_SECOND) < 0 ||
            decode_request(header, &request) < 0 ||
            dispatch(server, socket_fd, &request) < 0) {
            break;
        }
    }
}

static int serve(struct server *server, int listener)
{
    int ready;
    while ((ready = wait_socket(listener, POLLIN, 0)) > 0) {
        int client = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
        if (client < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK ||
                errno == ECONNABORTED || errno == ENETDOWN || errno == EPROTO ||
                errno == ENOPROTOOPT || errno == EHOSTDOWN || errno == ENONET ||
                errno == EHOSTUNREACH || errno == EOPNOTSUPP || errno == ENETUNREACH) {
                continue;
            }
            perror("accept");
            return EXIT_FAILURE;
        }
        serve_client(server, client);
        close(client);
    }
    if (ready < 0) {
        perror("poll listener");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}

int main(int argc, char **argv)
{
    struct server server = {
        .config = {.host = "127.0.0.1", .port = "9000", .timeout = 10,
                   .capture_timeout_ms = 1000, .capture = {.width = 320, .height = 240}}
    };
    int options = parse_options(argc, argv, &server.config);
    if (options != 0) {
        usage(options > 0 ? stdout : stderr, argv[0]);
        return options > 0 ? EXIT_SUCCESS : EXIT_FAILURE;
    }
    if (setup_signals() < 0) {
        perror("signals");
        return EXIT_FAILURE;
    }
    server.image_length = (uint32_t)server.config.capture.width * server.config.capture.height
                          + IMAGE_METADATA_SIZE;
    server.image = malloc(2 * server.image_length);
    if (!server.image) {
        perror("malloc image");
        return EXIT_FAILURE;
    }
    int status = EXIT_FAILURE;
    int listener = open_listener(&server.config);
    if (listener >= 0) {
        if (announce_listener(listener) == 0) {
            status = serve(&server, listener);
        }
        close(listener);
    }
    free(server.image);
    return status;
}
