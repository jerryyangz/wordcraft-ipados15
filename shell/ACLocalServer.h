//
//  ACLocalServer.h
//  CraftShell (Objective-C reimplementation)
//
//  A minimal, dependency-free HTTP/1.1 static file server that serves the
//  bundled `web/` directory over 127.0.0.1 on an ephemeral port.
//  Written in pure Objective-C + BSD sockets: no Swift runtime required.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ACLocalServer : NSObject

/// The loopback port chosen by the kernel (0 until `start` succeeds).
@property (nonatomic, readonly) UInt16 port;

/// e.g. @"http://127.0.0.1:49152/" — always ends with a slash.
@property (nonatomic, readonly, copy) NSString *baseURL;

/// Root directory served (Bundle.app/web).
@property (nonatomic, readonly, copy) NSString *rootPath;

/// Whether the accept loop is currently running (read-only to clients).
@property (nonatomic, readonly, assign) BOOL running;

+ (instancetype)sharedServer;

/// Starts the accept loop. Safe to call more than once (no-op after first success).
/// Returns YES on success; on failure `error` is populated.
- (BOOL)startWithError:(NSError **)error;

/// Stops the accept loop and closes the listening socket.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
