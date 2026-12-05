//
//  ViewController.m
//  CraftShell (Objective-C reimplementation)
//
//  The injection script below is reproduced from the original CraftShell
//  (extracted from the shipped IPA) so behaviour matches the Swift shell:
//    - hide navigator.gpu so the wgpu build falls back to WebGL2
//    - disable service workers (offline bundle must not cache stale assets)
//    - bridge blob: downloads to the Files app via WKScriptMessageHandler
//

#import "ViewController.h"
#import "ACLocalServer.h"
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface ViewController () <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UIDocumentPickerDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIView *loadingView;
@property (nonatomic, strong) UILabel *diagLabel;
@property (nonatomic, copy) void (^openPanelCompletion)(NSArray<NSURL *> * _Nullable URLs);
@end

@implementation ViewController

#pragma mark - Injected JS (verbatim from original CraftShell)

static NSString * const kInjectionScript = @"(function () {"
    "  // The Craft wgpu build probes navigator.gpu before falling back to WebGL2."
    "  // WKWebView may expose a WebGPU object that cannot actually create a device,"
    "  // so hide it explicitly. This runs at document start, before WASM import."
    "  try {"
    "    Object.defineProperty(navigator, 'gpu',"
    "                          { value: undefined, configurable: true });"
    "  } catch (e) { console.warn('Craft: cannot override navigator.gpu', e); }"
    "  // Offline bundles must never register a service worker: the shell already"
    "  // serves every asset from the app bundle, and a stale SW cache would"
    "  // otherwise survive app upgrades."
    "  try {"
    "    Object.defineProperty(navigator, 'serviceWorker',"
    "                          { value: undefined, configurable: true });"
    "  } catch (e) { console.warn('Craft: cannot disable serviceWorker', e); }"
    "  function base64(buf) {"
    "    var bytes = new Uint8Array(buf), parts = [], step = 0x8000;"
    "    for (var i = 0; i < bytes.length; i += step) {"
    "      parts.push(String.fromCharCode.apply(null, bytes.subarray(i, i + step)));"
    "    }"
    "    return btoa(parts.join(''));"
    "  }"
    "  document.addEventListener('click', function (e) {"
    "    var t = e.target;"
    "    var a = (t && t.closest) ? t.closest('a[download]') : null;"
    "    if (!a) return;"
    "    var href = a.href || '';"
    "    if (href.indexOf('blob:') !== 0) return;"
    "    e.preventDefault();"
    "    e.stopPropagation();"
    "    fetch(href).then(function (r) { return r.arrayBuffer(); }).then(function (b) {"
    "      window.webkit.messageHandlers.ccDownload.postMessage({"
    "        name: a.download || 'export.bin',"
    "        data: base64(b)"
    "      });"
    "    }).catch(function (err) { console.error('Craft export failed', err); });"
    "  }, true);"
    "  function diag(tag, msg) {"
    "    try { window.webkit.messageHandlers.ccDiag.postMessage(tag + ': ' + msg); } catch (e) {}"
    "  }"
    "  window.addEventListener('error', function (e) {"
    "    diag('JS_ERROR', (e.message || '?') + ' @' + (e.filename || '?') + ':' + (e.lineno || '?'));"
    "  });"
    "  window.addEventListener('unhandledrejection', function (e) {"
    "    var r = e.reason; diag('REJECT', (r && (r.message || r.toString())) || '?');"
    "  });"
    "  window.addEventListener('load', function () {"
    "    setTimeout(function () {"
    "      diag('STATE', 'wasmBindings=' + (!!window.wasmBindings)"
    "        + ' canvas=' + (!!document.getElementById('wordcraft_canvas'))"
    "        + ' webgl=' + (function(){ try {"
    "            var c=document.createElement('canvas');"
    "            return !!(c.getContext('webgl2')||c.getContext('webgl'));"
    "          } catch(e){ return 'err'; } })());"
    "    }, 6000);"
    "  });"
    "})();";

static NSString * const kGLProbeScript = @"(function () {"
    "  var cs = document.querySelectorAll('canvas');"
    "  for (var i = 0; i < cs.length; i++) {"
    "    var gl = cs[i].getContext('webgl2') || cs[i].getContext('webgl');"
    "    if (gl) return gl.isContextLost() ? 'lost' : 'ok';"
    "  }"
    "  return 'nogl';"
    "})()";

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1.0];

    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    config.allowsInlineMediaPlayback = YES;
    config.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;

    WKUserScript *script = [[WKUserScript alloc] initWithSource:kInjectionScript
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:NO];
    [config.userContentController addUserScript:script];
    [config.userContentController addScriptMessageHandler:self name:@"ccDownload"];
    [config.userContentController addScriptMessageHandler:self name:@"ccDiag"];

    // Encourage desktop-class UA so eframe enables full keyboard/shortcut support on iPad.
    config.applicationNameForUserAgent = @"Version/17.0 Safari/605.1.15";

    WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    webView.translatesAutoresizingMaskIntoConstraints = NO;
    webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    webView.navigationDelegate = self;
    webView.UIDelegate = self;
    webView.backgroundColor = [UIColor colorWithWhite:0.94 alpha:1.0];
    webView.scrollView.bounces = NO;
    if (@available(iOS 14.0, *)) {
        webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    }
    [self.view addSubview:webView];
    self.webView = webView;

    [NSLayoutConstraint activateConstraints:@[
        [webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [webView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = @"Loading WordCraft…";
    label.textColor = [UIColor colorWithWhite:0.35 alpha:1.0];
    label.font = [UIFont systemFontOfSize:14];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.hidden = YES;
    [self.view addSubview:label];
    self.statusLabel = label;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:24],
        [label.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-24],
        [label.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];

    [self loadPage];
}

- (void)loadPage {
    ACLocalServer *server = [ACLocalServer sharedServer];
    if (!server.running || server.port == 0) {
        [self showStatus:@"本地服务器启动失败，请重装。"];
        return;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%u/index.html",
                                       (unsigned)server.port]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                      cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                  timeoutInterval:30];
    [self.webView loadRequest:req];
}

- (void)showStatus:(NSString *)text {
    self.statusLabel.text = text;
    self.statusLabel.hidden = NO;
    [self.view bringSubviewToFront:self.statusLabel];
}

- (void)reloadIfContextLost {
    [self.webView evaluateJavaScript:kGLProbeScript completionHandler:^(id result, NSError *error) {
        NSString *state = [result isKindOfClass:[NSString class]] ? result : @"unknown";
        NSLog(@"[CraftShell] WebGL state after foreground: %@", state);
        if ([state isEqualToString:@"lost"] || [state isEqualToString:@"nogl"]) {
            [self.webView reload];
        }
    }];
}


- (void)appendDiag:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.diagLabel) {
            UILabel *d = [[UILabel alloc] initWithFrame:CGRectZero];
            d.translatesAutoresizingMaskIntoConstraints = NO;
            d.font = [UIFont fontWithName:@"Menlo" size:10];
            d.textColor = [UIColor whiteColor];
            d.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
            d.numberOfLines = 0;
            d.lineBreakMode = NSLineBreakByWordWrapping;
            [self.view addSubview:d];
            self.diagLabel = d;
            [NSLayoutConstraint activateConstraints:@[
                [d.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
                [d.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
                [d.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-8],
            ]];
        }
        NSString *cur = self.diagLabel.text ?: @"";
        // Keep only last few lines to avoid covering the app.
        NSMutableArray *lines = [NSMutableArray arrayWithArray:[cur componentsSeparatedByString:@"\n"]];
        [lines addObject:text];
        while (lines.count > 4) [lines removeObjectAtIndex:0];
        self.diagLabel.text = [lines componentsJoinedByString:@"\n"];
        [self.view bringSubviewToFront:self.diagLabel];
    });
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    NSLog(@"[CraftShell] navigation finished");
    self.statusLabel.hidden = YES;
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    NSLog(@"[CraftShell] navigation failed: %@", error);
    [self showStatus:[NSString stringWithFormat:@"加载失败：%@", error.localizedDescription]];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    NSLog(@"[CraftShell] provisional navigation failed: %@", error);
    [self showStatus:[NSString stringWithFormat:@"加载失败：%@", error.localizedDescription]];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    NSLog(@"[CraftShell] WebContent terminated (jetsam?)");
    [webView reload];
}

#pragma mark - WKUIDelegate (native file open panel)

// WKWebView on iOS does not show a file picker for <input type="file"> unless
// the host app implements this delegate method. WordCraft's "Browse..." button
// is exactly such an input, so without it the tap does nothing.
- (void)webView:(WKWebView *)webView
runOpenPanelWithParameters:(WKOpenPanelParameters *)parameters
initiatedByFrame:(WKFrameInfo *)frame
completionHandler:(void (^)(NSArray<NSURL *> * _Nullable URLs))completionHandler {
    NSLog(@"[CraftShell] open panel: multi=%d dirs=%d",
          parameters.allowsMultipleSelection, parameters.allowsDirectories);
    self.openPanelCompletion = completionHandler;

    UIDocumentPickerViewController *picker;
    if (@available(iOS 14.0, *)) {
        // asCopy gives the web view a temp file it can read without
        // security-scoped URL handling.
        NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObjects:
                                          UTTypeItem, UTTypeData, UTTypeContent,
                                          UTTypeText, UTTypePlainText, nil];
        picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types
                                                                            asCopy:YES];
    } else {
        picker = [[UIDocumentPickerViewController alloc]
                  initWithDocumentTypes:@[@"public.item"] inMode:UIDocumentPickerModeImport];
    }
    picker.allowsMultipleSelection = parameters.allowsMultipleSelection;
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    void (^done)(NSArray<NSURL *> * _Nullable) = self.openPanelCompletion;
    self.openPanelCompletion = nil;
    [controller dismissViewControllerAnimated:YES completion:nil];
    if (done) done(urls);
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    void (^done)(NSArray<NSURL *> * _Nullable) = self.openPanelCompletion;
    self.openPanelCompletion = nil;
    [controller dismissViewControllerAnimated:YES completion:nil];
    if (done) done(nil);
}

#pragma mark - WKScriptMessageHandler (blob download → Files)

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.name isEqualToString:@"ccDiag"]) {
        NSString *text = [message.body isKindOfClass:[NSString class]] ? message.body : @"?";
        NSLog(@"[CraftShell][Diag] %@", text);
        [self appendDiag:text];
        return;
    }
    if (![message.name isEqualToString:@"ccDownload"]) return;
    NSDictionary *payload = [message.body isKindOfClass:[NSDictionary class]] ? message.body : @{};
    NSString *name = payload[@"name"] ?: @"export.bin";
    NSString *b64 = payload[@"data"];
    if (!b64) return;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    if (!data) return;

    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *dir = paths.firstObject ?: NSTemporaryDirectory();
    NSString *safeName = [[name componentsSeparatedByString:@"/"] lastObject] ?: @"export.bin";
    NSURL *fileURL = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:safeName]];
    if ([data writeToURL:fileURL atomically:YES]) {
        if (@available(iOS 13.0, *)) {
            UIActivityViewController *ac = [[UIActivityViewController alloc]
                                            initWithActivityItems:@[fileURL]
                                            applicationActivities:nil];
            ac.popoverPresentationController.sourceView = self.view;
            ac.popoverPresentationController.sourceRect = self.view.bounds;
            [self presentViewController:ac animated:YES completion:nil];
        }
    }
}

@end
