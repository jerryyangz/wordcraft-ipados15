//
//  AppDelegate.m
//  CraftShell (Objective-C reimplementation)
//

#import "AppDelegate.h"
#import "ViewController.h"
#import "ACLocalServer.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    NSError *serverError = nil;
    if (![[ACLocalServer sharedServer] startWithError:&serverError]) {
        NSLog(@"[CraftShell] server failed: %@", serverError);
    } else {
        NSLog(@"[CraftShell] server ready at %@", [ACLocalServer sharedServer].baseURL);
    }

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    ViewController *vc = [[ViewController alloc] init];
    self.window.rootViewController = vc;
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    // The original shell noted WebGL contexts can be lost after foregrounding.
    // Reloading the web view is the simplest reliable recovery.
    if ([self.window.rootViewController isKindOfClass:[ViewController class]]) {
        [(ViewController *)self.window.rootViewController reloadIfContextLost];
    }
}

@end
