//
//  ACLocalServer.m
//  CraftShell (Objective-C reimplementation)
//

#import "ACLocalServer.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

@interface ACLocalServer ()
@property (nonatomic, readwrite) UInt16 port;
@property (nonatomic, readwrite, copy) NSString *baseURL;
@property (nonatomic, readwrite, copy) NSString *rootPath;
@property (nonatomic, assign) int listenFD;
@property (nonatomic, strong) dispatch_queue_t acceptQueue;
@property (nonatomic, strong) dispatch_source_t acceptSource;
@property (nonatomic, readwrite, assign) BOOL running;
@end

@implementation ACLocalServer

+ (instancetype)sharedServer {
    static ACLocalServer *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [[self alloc] init];
    });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _listenFD = -1;
        _port = 0;
        _running = NO;
        _acceptQueue = dispatch_queue_create("com.artcraft.localserver.accept",
                                             DISPATCH_QUEUE_SERIAL);
        NSString *resource = [[NSBundle mainBundle] resourcePath] ?: @"";
        _rootPath = [resource stringByAppendingPathComponent:@"web"];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

#pragma mark - Public

- (BOOL)startWithError:(NSError **)error {
    if (self.running) return YES;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:errno
                                            userInfo:@{NSLocalizedDescriptionKey: @"socket() failed"}];
        return NO;
    }

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0; // ephemeral

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:e
                                            userInfo:@{NSLocalizedDescriptionKey: @"bind() failed"}];
        return NO;
    }

    socklen_t alen = sizeof(addr);
    if (getsockname(fd, (struct sockaddr *)&addr, &alen) == 0) {
        self.port = ntohs(addr.sin_port);
        self.baseURL = [NSString stringWithFormat:@"http://127.0.0.1:%u/", (unsigned)self.port];
    }

    if (listen(fd, 16) != 0) {
        int e = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                                code:e
                                            userInfo:@{NSLocalizedDescriptionKey: @"listen() failed"}];
        return NO;
    }

    self.listenFD = fd;

    __weak typeof(self) weakSelf = self;
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                   (uintptr_t)fd, 0, self.acceptQueue);
    dispatch_source_set_event_handler(src, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        while (YES) {
            struct sockaddr_in client;
            socklen_t clen = sizeof(client);
            int cfd = accept(fd, (struct sockaddr *)&client, &clen);
            if (cfd < 0) break;
            int nodelay = 1;
            setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
#ifdef SO_NOSIGPIPE
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &nodelay, sizeof(nodelay));
#endif
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                [strongSelf handleClient:cfd];
            });
        }
    });
    dispatch_source_set_cancel_handler(src, ^{
        if (fd >= 0) close(fd);
    });
    self.acceptSource = src;
    self.running = YES;
    dispatch_resume(src);

    NSLog(@"[CraftShell] static server ready at %@", self.baseURL);
    return YES;
}

- (void)stop {
    if (!self.running) return;
    self.running = NO;
    if (self.acceptSource) {
        dispatch_source_cancel(self.acceptSource);
        self.acceptSource = nil;
    }
    self.listenFD = -1;
}

#pragma mark - HTTP

- (void)handleClient:(int)fd {
    // Read request head (max 16 KB).
    NSMutableData *buf = [NSMutableData dataWithCapacity:4096];
    char tmp[4096];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while (![self headComplete:buf]) {
        if ([NSDate date].timeIntervalSince1970 > deadline.timeIntervalSince1970) {
            close(fd); return;
        }
        ssize_t n = recv(fd, tmp, sizeof(tmp), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd); return;
        }
        if (n == 0) { close(fd); return; }
        [buf appendBytes:tmp length:(NSUInteger)n];
        if (buf.length > 16 * 1024) { close(fd); return; }
    }

    NSString *head = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding]
                     ?: [[NSString alloc] initWithData:buf encoding:NSISOLatin1StringEncoding];
    if (!head) { close(fd); return; }

    NSString *firstLine = [[head componentsSeparatedByString:@"\r\n"] firstObject] ?: @"";
    NSArray *parts = [firstLine componentsSeparatedByString:@" "];
    if (parts.count < 2) { close(fd); return; }
    NSString *method = parts[0];
    NSString *rawPath = parts[1];

    if (![method isEqualToString:@"GET"] && ![method isEqualToString:@"HEAD"]) {
        [self sendStatus:405 reason:@"Method Not Allowed" fd:fd body:nil headers:nil];
        close(fd); return;
    }

    // Strip query / fragment and percent-decode.
    NSString *path = [[rawPath componentsSeparatedByString:@"?"] firstObject] ?: @"/";
    path = [[path componentsSeparatedByString:@"#"] firstObject] ?: @"/";
    path = [path stringByRemovingPercentEncoding] ?: path;
    if (path.length == 0 || ![path hasPrefix:@"/"]) path = @"/";

    // Resolve safely inside root (reject traversal).
    NSString *root = [self.rootPath stringByStandardizingPath];
    NSString *relative = [path stringByReplacingOccurrencesOfString:@"/" withString:@""];
    // Take only the path component after leading slash, preserving subdirs.
    NSString *sub = [path substringFromIndex:1];
    NSString *candidate = [root stringByAppendingPathComponent:sub];
    candidate = [candidate stringByStandardizingPath];
    if (![candidate hasPrefix:root]) {
        [self sendStatus:403 reason:@"Forbidden" fd:fd body:nil headers:nil];
        close(fd); return;
    }
    (void)relative;

    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:candidate isDirectory:&isDir]) {
        [self sendStatus:404 reason:@"Not Found" fd:fd body:nil headers:nil];
        [self logRequest:method path:rawPath status:404 bytes:0];
        close(fd); return;
    }
    if (isDir) candidate = [candidate stringByAppendingPathComponent:@"index.html"];

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:candidate error:nil];
    unsigned long long fileSize = [attrs[NSFileSize] unsignedLongLongValue];
    NSString *mime = [self mimeTypeForPath:candidate];

    // Parse Range header (WebKit uses concurrent Range requests for WASM streaming).
    unsigned long long start = 0;
    unsigned long long end = fileSize ? fileSize - 1 : 0;
    BOOL partial = NO;
    NSString *rangeHeader = [self headerValueForKey:@"Range" inHead:head];
    if (rangeHeader && [rangeHeader hasPrefix:@"bytes="]) {
        NSString *spec = [rangeHeader substringFromIndex:6];
        NSArray *comps = [spec componentsSeparatedByString:@","];
        if (comps.count == 1) {
            NSString *one = [comps[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSArray *ab = [one componentsSeparatedByString:@"-"];
            if (ab.count == 2) {
                NSString *a = ab[0];
                NSString *bStr = ab[1];
                BOOL validStart = YES;
                if (a.length > 0) {
                    start = (unsigned long long)[a longLongValue];
                    if (start >= fileSize) validStart = NO;
                } else {
                    unsigned long long suffix = (unsigned long long)[bStr longLongValue];
                    start = (fileSize > suffix) ? (fileSize - suffix) : 0;
                    end = fileSize ? fileSize - 1 : 0;
                    bStr = nil;
                }
                if (validStart) {
                    if (bStr.length > 0) {
                        unsigned long long reqEnd = (unsigned long long)[bStr longLongValue];
                        if (reqEnd >= fileSize) reqEnd = fileSize - 1;
                        end = MAX(start, reqEnd);
                    }
                    partial = YES;
                }
            }
        }
    }

    unsigned long long contentLength = partial ? (end - start + 1) : fileSize;
    BOOL isHEAD = [method isEqualToString:@"HEAD"];

    // CORS header is REQUIRED: index.html uses ES modules + crossorigin="anonymous"
    // modulepreload. Without ACAO the module graph is blocked -> blank page.
    NSMutableString *h = [NSMutableString string];
    if (partial) {
        [h appendFormat:@"HTTP/1.1 206 Partial Content\r\n"
                        @"Content-Type: %@\r\n"
                        @"Content-Length: %llu\r\n"
                        @"Content-Range: bytes %llu-%llu/%llu\r\n"
                        @"Accept-Ranges: bytes\r\n",
                        mime, (unsigned long long)(isHEAD ? 0 : contentLength),
                        start, end, fileSize];
    } else {
        [h appendFormat:@"HTTP/1.1 200 OK\r\n"
                        @"Content-Type: %@\r\n"
                        @"Content-Length: %llu\r\n"
                        @"Accept-Ranges: bytes\r\n",
                        mime, (unsigned long long)(isHEAD ? 0 : contentLength)];
    }
    [h appendString:@"Access-Control-Allow-Origin: *\r\n"
                    @"Cache-Control: no-store\r\n"
                    @"Connection: close\r\n\r\n"];
    if (![self writeAll:[h dataUsingEncoding:NSUTF8StringEncoding] fd:fd]) {
        close(fd); return;
    }

    // Stream the file in 64 KB chunks. Never load the whole 68 MB wasm into
    // memory: concurrent Range requests each doing dataWithContentsOfFile
    // exhausted WebContent memory and caused a reload loop / white screen.
    if (!isHEAD && contentLength > 0) {
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:candidate];
        [fh seekToFileOffset:start];
        unsigned long long remaining = contentLength;
        const unsigned long long chunk = 64 * 1024;
        while (remaining > 0) {
            NSUInteger want = (NSUInteger)MIN(remaining, chunk);
            @autoreleasepool {
                NSData *piece = [fh readDataOfLength:want];
                if (piece.length == 0) break;
                if (![self writeAll:piece fd:fd]) break;
                remaining -= piece.length;
            }
        }
        [fh closeFile];
    }
    [self logRequest:method path:rawPath status:(partial ? 206 : 200) bytes:(NSUInteger)contentLength];
    close(fd);
}

- (BOOL)headComplete:(NSData *)data {
    if (data.length < 4) return NO;
    const char *bytes = data.bytes;
    for (NSUInteger i = 0; i + 3 < data.length; i++) {
        if (bytes[i] == '\r' && bytes[i+1] == '\n' && bytes[i+2] == '\r' && bytes[i+3] == '\n') return YES;
    }
    return NO;
}

- (nullable NSString *)headerValueForKey:(NSString *)key inHead:(NSString *)head {
    NSArray *lines = [head componentsSeparatedByString:@"\r\n"];
    for (NSString *line in lines) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *k = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([k caseInsensitiveCompare:key] == NSOrderedSame) {
            return [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
    }
    return nil;
}

- (BOOL)writeAll:(NSData *)data fd:(int)fd {
    const uint8_t *p = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining > 0) {
        ssize_t n = write(fd, p, remaining);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        p += n;
        remaining -= (NSUInteger)n;
    }
    return YES;
}

- (void)sendStatus:(int)code reason:(NSString *)reason fd:(int)fd body:(nullable NSData *)body headers:(nullable NSDictionary<NSString *, NSString *> *)headers {
    NSMutableString *h = [NSMutableString stringWithFormat:@"HTTP/1.1 %d %@\r\n", code, reason];
    if (headers) {
        for (NSString *k in headers) [h appendFormat:@"%@: %@\r\n", k, headers[k]];
    }
    if (![h containsString:@"Content-Type:"]) [h appendString:@"Content-Type: text/plain; charset=utf-8\r\n"];
    [h appendFormat:@"Content-Length: %lu\r\nConnection: close\r\n\r\n", (unsigned long)(body ? body.length : 0)];
    NSMutableData *resp = [NSMutableData dataWithData:[h dataUsingEncoding:NSUTF8StringEncoding]];
    if (body) [resp appendData:body];
    [self writeAll:resp fd:fd];
}

- (NSString *)mimeTypeForPath:(NSString *)path {
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqualToString:@"html"]) return @"text/html; charset=utf-8";
    if ([ext isEqualToString:@"js"])    return @"application/javascript; charset=utf-8";
    if ([ext isEqualToString:@"mjs"])   return @"application/javascript; charset=utf-8";
    if ([ext isEqualToString:@"wasm"])  return @"application/wasm";
    if ([ext isEqualToString:@"css"])   return @"text/css; charset=utf-8";
    if ([ext isEqualToString:@"json"])  return @"application/json; charset=utf-8";
    if ([ext isEqualToString:@"txt"])   return @"text/plain; charset=utf-8";
    if ([ext isEqualToString:@"md"])    return @"text/plain; charset=utf-8";
    if ([ext isEqualToString:@"ico"])   return @"image/x-icon";
    if ([ext isEqualToString:@"png"])   return @"image/png";
    if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) return @"image/jpeg";
    if ([ext isEqualToString:@"svg"])   return @"image/svg+xml";
    if ([ext isEqualToString:@"woff2"]) return @"font/woff2";
    if ([ext isEqualToString:@"woff"])  return @"font/woff";
    if ([ext isEqualToString:@"ttf"])   return @"font/ttf";
    return @"application/octet-stream";
}

- (void)logRequest:(NSString *)method path:(NSString *)path status:(int)status bytes:(NSUInteger)bytes {
    NSString *line = [NSString stringWithFormat:@"%@ %@ -> %d (%lu bytes)",
                      method, path, status, (unsigned long)bytes];
    NSLog(@"[CraftShell] %@", line);
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *doc = paths.firstObject ?: NSTemporaryDirectory();
        NSString *logPath = [doc stringByAppendingPathComponent:@"craft-server.log"];
        NSString *entry = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], line];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        } else {
            [[entry dataUsingEncoding:NSUTF8StringEncoding] writeToFile:logPath atomically:YES];
        }
    }
}

@end
