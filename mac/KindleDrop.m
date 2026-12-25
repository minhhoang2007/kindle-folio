// Kindle Drop: move books between a Mac and a Kindle running Simple Home.
// Uses the USB cable when the Kindle is mounted, and Wi-Fi otherwise.

#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonDigest.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/tcp.h>
#import <poll.h>
#import <sys/socket.h>

static NSString *const kVolume = @"/Volumes/Kindle";
static NSString *const kUSBBooks = @"/Volumes/Kindle/documents/Books";
static const uint16_t kPort = 8377;

static NSArray<NSString *> *BookTypes(void) {
    return @[ @"pdf", @"epub", @"mobi", @"azw", @"azw3", @"fb2", @"djvu", @"djv", @"cbz",
              @"cbr", @"txt", @"md", @"html", @"htm", @"rtf", @"docx", @"chm", @"zip" ];
}

static NSString *SHA256(NSData *data) {
    unsigned char out[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    const uint8_t *p = data.bytes;
    for (NSUInteger left = data.length; left > 0;) {
        CC_LONG n = (CC_LONG)MIN(left, (NSUInteger)1 << 20);
        CC_SHA256_Update(&ctx, p, n);
        p += n;
        left -= n;
    }
    CC_SHA256_Final(out, &ctx);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", out[i]];
    return hex;
}

static NSString *MD5(NSData *data) {
    unsigned char out[CC_MD5_DIGEST_LENGTH];
    CC_MD5_CTX ctx;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // a checksum, not security
    CC_MD5_Init(&ctx);
    const uint8_t *p = data.bytes;
    for (NSUInteger left = data.length; left > 0;) {
        CC_LONG n = (CC_LONG)MIN(left, (NSUInteger)1 << 20);
        CC_MD5_Update(&ctx, p, n);
        p += n;
        left -= n;
    }
    CC_MD5_Final(out, &ctx);
#pragma clang diagnostic pop
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", out[i]];
    return hex;
}

static NSString *FileSize(unsigned long long bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes
                                          countStyle:NSByteCountFormatterCountStyleFile];
}

static NSURL *FreeURL(NSURL *folder, NSString *name) {
    NSURL *url = [folder URLByAppendingPathComponent:name];
    NSString *stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:url.path]; n++)
        url = [folder URLByAppendingPathComponent:
                          [NSString stringWithFormat:@"%@ (%d).%@", stem, n, ext]];
    return url;
}

typedef void (^Reply)(NSDictionary *answer);

#pragma mark - Link

// Both ways of reaching the Kindle look the same to the window.
@protocol KindleLink <NSObject>
@property(copy) void (^onStatus)(NSString *text);
@property(copy) void (^onProgress)(double fraction);
@property(copy) void (^onClosed)(NSString *reason);
@property(copy) dispatch_block_t onOpen;
@property(readonly) BOOL isOpen;
- (void)connect;
- (void)disconnect;
- (void)rest;  // nothing left to do for now
- (void)ask:(NSDictionary *)request reply:(Reply)reply;
- (void)send:(NSData *)file name:(NSString *)name reply:(Reply)reply;
- (void)fetch:(NSString *)name done:(void (^)(NSData *body, NSString *error))done;
@end

#pragma mark - Wi-Fi

static NSString *const kHostKey = @"KindleHost";
static NSString *const kKindleKey = @"KindleID";
static NSString *const kSecretKey = @"KindleKey";
static NSString *const kMacKey = @"MacID";
static const NSTimeInterval kPatience = 6 * 60 * 60;

@interface WiFiLink : NSObject <KindleLink>
@end

@implementation WiFiLink {
    dispatch_queue_t _queue;  // all socket work happens here
    int _fd;
    NSMutableData *_in;
    NSUInteger _attempt;      // changes when the user gives up on a connection
    BOOL _open, _connecting;
}
@synthesize onStatus = _onStatus, onProgress = _onProgress, onClosed = _onClosed, onOpen = _onOpen;

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("kindledrop.wifi", DISPATCH_QUEUE_SERIAL);
        _fd = -1;
        _in = [NSMutableData data];
    }
    return self;
}

- (BOOL)isOpen { return _open; }

- (void)main:(dispatch_block_t)block { dispatch_async(dispatch_get_main_queue(), block); }

- (void)status:(NSString *)text { [self main:^{ self.onStatus(text); }]; }

static int Dial(in_addr_t address) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    fcntl(fd, F_SETFL, O_NONBLOCK);
    struct sockaddr_in to = { .sin_len = sizeof to, .sin_family = AF_INET,
                              .sin_port = htons(kPort), .sin_addr.s_addr = address };
    if (connect(fd, (struct sockaddr *)&to, sizeof to) == 0 || errno == EINPROGRESS) return fd;
    close(fd);
    return -1;
}

// Dials every address at once and returns the first that greets like a Kindle.
- (int)firstKindleAmong:(const in_addr_t *)addresses count:(int)count
               greeting:(NSDictionary **)greeting host:(in_addr_t *)host {
    NSString *wanted = [NSUserDefaults.standardUserDefaults stringForKey:kKindleKey];
    for (int from = 0; from < count; from += 128) {
        int size = MIN(128, count - from), found = -1;
        struct pollfd fds[128];
        for (int i = 0; i < size; i++)
            fds[i] = (struct pollfd){ .fd = Dial(addresses[from + i]), .events = POLLIN };
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:count == 1 ? 3 : 2];
        while (found < 0 && deadline.timeIntervalSinceNow > 0) {
            if (poll(fds, (nfds_t)size, (int)(deadline.timeIntervalSinceNow * 1000)) <= 0) break;
            for (int i = 0; i < size && found < 0; i++) {
                if (fds[i].fd < 0 || !fds[i].revents) continue;
                char line[1024];
                ssize_t n = recv(fds[i].fd, line, sizeof line, MSG_PEEK);
                char *end = n > 0 ? memchr(line, '\n', (size_t)n) : NULL;
                NSDictionary *hello = end ? [NSJSONSerialization
                    JSONObjectWithData:[NSData dataWithBytes:line length:(NSUInteger)(end - line)]
                               options:0 error:nil] : nil;
                if ([hello isKindOfClass:NSDictionary.class] &&
                    [hello[@"device"] isEqual:@"kindle-drop"] &&
                    (!wanted || [hello[@"id"] isEqual:wanted])) {
                    recv(fds[i].fd, line, (size_t)(end - line) + 1, 0);
                    found = fds[i].fd;
                    *greeting = hello;
                    *host = addresses[from + i];
                } else if (n == 0 || (n > 0 && end) || (n < 0 && errno != EAGAIN)) {
                    close(fds[i].fd);
                    fds[i].fd = -1;
                }
            }
        }
        for (int i = 0; i < size; i++)
            if (fds[i].fd >= 0 && fds[i].fd != found) close(fds[i].fd);
        if (found >= 0) return found;
    }
    return -1;
}

- (int)search:(NSDictionary **)greeting host:(in_addr_t *)host {
    NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:kHostKey];
    in_addr_t known = last ? inet_addr(last.UTF8String) : INADDR_NONE;
    if (known != INADDR_NONE) {
        int fd = [self firstKindleAmong:&known count:1 greeting:greeting host:host];
        if (fd >= 0) return fd;
    }
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return -1;
    int fd = -1;
    for (struct ifaddrs *item = list; item && fd < 0; item = item->ifa_next) {
        if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET || !item->ifa_netmask ||
            (item->ifa_flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) || !(item->ifa_flags & IFF_UP)) continue;
        uint32_t mine = ntohl(((struct sockaddr_in *)item->ifa_addr)->sin_addr.s_addr);
        uint32_t mask = ntohl(((struct sockaddr_in *)item->ifa_netmask)->sin_addr.s_addr);
        // On a large network look at the 1024 addresses around this Mac.
        if (~mask > 1023) mask = ~(uint32_t)1023;
        in_addr_t near[1024];
        int count = 0;
        for (uint32_t a = (mine & mask) + 1; a < (mine | ~mask); a++)
            if (a != mine) near[count++] = htonl(a);
        if (count) fd = [self firstKindleAmong:near count:count greeting:greeting host:host];
    }
    freeifaddrs(list);
    return fd;
}

- (void)connect {
    if (_open || _connecting) return;
    _connecting = YES;
    NSUInteger attempt = ++_attempt;
    self.onStatus(@"Looking for your Kindle…");
    dispatch_async(_queue, ^{ [self dial:attempt]; });
}

- (void)dial:(NSUInteger)attempt {
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    NSDate *giveUp = [NSDate dateWithTimeIntervalSinceNow:kPatience];
    NSDictionary *greeting = nil;
    in_addr_t host = 0;
    int fd = -1;
    for (int tries = 1; fd < 0 && attempt == _attempt && giveUp.timeIntervalSinceNow > 0; tries++) {
        fd = [self search:&greeting host:&host];
        if (fd >= 0) break;
        if (tries == 4)
            [self status:@"Waiting for your Kindle. This goes ahead as soon as it is awake and on the "
                         @"same Wi-Fi. If it is awake now, tap Transfer on it."];
        sleep(tries < 10 ? 1 : 4);
    }
    if (attempt != _attempt) {
        if (fd >= 0) close(fd);
        return;
    }
    if (fd < 0) {
        [self fail:@"Kindle not found. Tap Transfer on the Kindle, and check that it is on the same "
                   @"Wi-Fi as this Mac. Also allow Kindle Drop in System Settings > Privacy & "
                   @"Security > Local Network."];
        return;
    }
    fcntl(fd, F_SETFL, 0);
    int yes = 1;
    struct timeval wait = { .tv_sec = 120 };
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
    _fd = fd;
    _in.length = 0;

    NSString *me = [saved stringForKey:kMacKey];
    if (!me) {
        me = NSUUID.UUID.UUIDString;
        [saved setObject:me forKey:kMacKey];
    }
    NSString *key = [saved stringForKey:kSecretKey], *nonce = greeting[@"nonce"];
    NSString *proof = key && [nonce isKindOfClass:NSString.class]
        ? SHA256([[key stringByAppendingString:nonce] dataUsingEncoding:NSUTF8StringEncoding]) : @"";
    if (!key) [self status:@"Tap Allow on the Kindle."];
    NSDictionary *answer = [self exchange:@{ @"op" : @"hello", @"id" : me, @"proof" : proof,
        @"name" : NSHost.currentHost.localizedName ?: @"Mac" }];
    if (![answer[@"ok"] boolValue]) {
        [self fail:answer[@"error"] ?: @"The Kindle did not answer. Tap Allow on it, then try again."];
        return;
    }
    if ([answer[@"key"] isKindOfClass:NSString.class]) [saved setObject:answer[@"key"] forKey:kSecretKey];
    wait.tv_sec = 40;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
    [saved setObject:greeting[@"id"] forKey:kKindleKey];
    struct in_addr address = { .s_addr = host };
    [saved setObject:@(inet_ntoa(address)) forKey:kHostKey];
    [self main:^{
        self->_open = YES;
        self->_connecting = NO;
        self.onOpen();
    }];
}

- (void)fail:(NSString *)reason {
    if (_fd >= 0) close(_fd);
    _fd = -1;
    [self main:^{
        self->_open = NO;
        self->_connecting = NO;
        self.onClosed(reason);
    }];
}

- (void)disconnect {
    _attempt++;
    _open = NO;
    _connecting = NO;
    if (_fd >= 0) shutdown(_fd, SHUT_RDWR);
}

// Hang up between batches, so a Kindle that fell asleep never leaves a dead
// connection behind. Dialing the same address again takes no time.
- (void)rest {
    if (!_open) return;
    _open = NO;
    dispatch_async(_queue, ^{
        if (self->_fd >= 0) close(self->_fd);
        self->_fd = -1;
    });
}

- (BOOL)write:(NSData *)data progress:(BOOL)progress {
    const uint8_t *p = data.bytes;
    NSUInteger done = 0;
    int shown = -1;
    while (done < data.length) {
        ssize_t n = send(_fd, p + done, MIN(data.length - done, (NSUInteger)65536), 0);
        if (n <= 0) return NO;
        done += (NSUInteger)n;
        int percent = (int)(100 * done / data.length);
        if (progress && percent != shown) {
            shown = percent;
            [self main:^{ self.onProgress(percent / 100.0); }];
        }
    }
    return YES;
}

- (BOOL)more {
    uint8_t buffer[65536];
    ssize_t n = recv(_fd, buffer, sizeof buffer, 0);
    if (n > 0) [_in appendBytes:buffer length:(NSUInteger)n];
    return n > 0;
}

- (NSDictionary *)answer {
    NSData *newline = [NSData dataWithBytes:"\n" length:1];
    NSRange end;
    while ((end = [_in rangeOfData:newline options:0 range:NSMakeRange(0, _in.length)]).location ==
           NSNotFound)
        if (![self more]) return nil;
    NSData *line = [_in subdataWithRange:NSMakeRange(0, end.location)];
    [_in replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
    id answer = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    return [answer isKindOfClass:NSDictionary.class] ? answer : nil;
}

- (NSDictionary *)exchange:(NSDictionary *)request {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:request options:0
                                                             error:nil] mutableCopy];
    [line appendBytes:"\n" length:1];
    return [self write:line progress:NO] ? [self answer] : nil;
}

- (void)ask:(NSDictionary *)request reply:(Reply)reply {
    dispatch_async(_queue, ^{
        NSDictionary *answer = [self exchange:request];
        if (answer) [self main:^{ reply(answer); }];
        else [self fail:@"The Kindle disconnected."];
    });
}

- (void)send:(NSData *)file name:(NSString *)name reply:(Reply)reply {
    dispatch_async(_queue, ^{
        NSDictionary *answer = [self exchange:@{ @"op" : @"put", @"name" : name,
                                                 @"size" : @(file.length), @"md5" : MD5(file) }];
        if ([answer[@"ok"] boolValue])
            answer = [self write:file progress:YES] ? [self answer] : nil;
        if (answer) [self main:^{ reply(answer); }];
        else [self fail:@"The Kindle disconnected before the book was finished."];
    });
}

- (void)fetch:(NSString *)name done:(void (^)(NSData *body, NSString *error))done {
    dispatch_async(_queue, ^{
        NSDictionary *answer = [self exchange:@{ @"op" : @"get", @"name" : name }];
        if (answer && ![answer[@"ok"] boolValue]) {
            [self main:^{ done(nil, answer[@"error"]); }];
            return;
        }
        NSUInteger size = [answer[@"size"] unsignedIntegerValue];
        while (answer && self->_in.length < size) {
            if (![self more]) answer = nil;
            double fraction = (double)self->_in.length / size;
            [self main:^{ self.onProgress(MIN(fraction, 1)); }];
        }
        if (!answer) {
            [self fail:@"The Kindle disconnected."];
            return;
        }
        NSData *body = [self->_in subdataWithRange:NSMakeRange(0, size)];
        [self->_in replaceBytesInRange:NSMakeRange(0, size) withBytes:NULL length:0];
        BOOL good = [MD5(body) isEqualToString:answer[@"md5"]];
        [self main:^{ done(good ? body : nil, good ? nil : @"The file arrived damaged, please try again"); }];
    });
}

@end

#pragma mark - Window

@interface DropView : NSView
@property(copy) void (^onFiles)(NSArray<NSURL *> *urls);
@end

@implementation DropView {
    BOOL _hover;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    return self;
}

- (NSArray<NSURL *> *)urls:(id<NSDraggingInfo>)info {
    return [info.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                  options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    _hover = YES;
    self.needsDisplay = YES;
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)info {
    _hover = NO;
    self.needsDisplay = YES;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    [self draggingExited:info];
    self.onFiles([self urls:info]);
    return YES;
}

- (void)drawRect:(NSRect)dirty {
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1.5, 1.5)
                                                         xRadius:12 yRadius:12];
    CGFloat dash[] = { 6, 4 };
    [path setLineDash:dash count:2 phase:0];
    path.lineWidth = 1.5;
    if (_hover) {
        [[NSColor.controlAccentColor colorWithAlphaComponent:0.12] setFill];
        [path fill];
    }
    [(_hover ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor) setStroke];
    [path stroke];
    NSString *text = @"Drop books here";
    NSDictionary *style = @{ NSFontAttributeName : [NSFont systemFontOfSize:17 weight:NSFontWeightMedium],
                             NSForegroundColorAttributeName : NSColor.secondaryLabelColor };
    NSSize size = [text sizeWithAttributes:style];
    [text drawAtPoint:NSMakePoint((NSWidth(self.bounds) - size.width) / 2,
                                  (NSHeight(self.bounds) - size.height) / 2)
        withAttributes:style];
}

@end

@interface App : NSObject <NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation App {
    NSWindow *_window;
    NSTextField *_status;
    NSProgressIndicator *_progress;
    NSTableView *_table;
    NSButton *_save, *_refresh, *_eject;
    NSArray<NSDictionary *> *_books;
    NSMutableArray<dispatch_block_t> *_jobs;
    BOOL _working;
    id<KindleLink> _link;
    NSArray<NSURL *> *_early;
}

- (void)makeLink {
    _link = [WiFiLink new];
    __weak App *weak = self;
    _link.onStatus = ^(NSString *text) { [weak say:text]; };
    _link.onProgress = ^(double fraction) { [weak progress:fraction]; };
    _link.onOpen = ^{ [weak next]; };
    _link.onClosed = ^(NSString *reason) { [weak stopped:reason]; };
}

// From the Services and Quick Actions menus in Finder.
- (void)sendToKindle:(NSPasteboard *)board userData:(NSString *)data error:(NSString **)error {
    [self receive:[board readObjectsForClasses:@[ NSURL.class ]
                                       options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }]];
}

// Books opened with this app or dropped on its Dock icon, and kindledrop:
// links from the Share menu extension.
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in urls) {
        if (url.isFileURL) {
            [files addObject:url];
            continue;
        }
        for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url
                                                resolvingAgainstBaseURL:NO].queryItems)
            if ([item.name isEqualToString:@"file"] && item.value.isAbsolutePath)
                [files addObject:[NSURL fileURLWithPath:item.value]];
    }
    [self receive:files];
}

- (void)receive:(NSArray<NSURL *> *)files {
    if (!_window) {  // opened by the file itself, the window comes next
        _early = files;
        return;
    }
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self addFiles:files];
}

- (NSButton *)button:(NSString *)title action:(SEL)action frame:(NSRect)frame {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.frame = frame;
    [_window.contentView addSubview:button];
    return button;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    _jobs = [NSMutableArray array];
    _books = @[];

    NSMenu *bar = [NSMenu new];
    NSMenuItem *item = [bar addItemWithTitle:@"" action:nil keyEquivalent:@""];
    item.submenu = [NSMenu new];
    [item.submenu addItemWithTitle:@"Quit Kindle Drop" action:@selector(terminate:) keyEquivalent:@"q"];
    NSApp.mainMenu = bar;

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 460, 500)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                    NSWindowStyleMaskMiniaturizable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Kindle Drop";
    _window.releasedWhenClosed = NO;
    NSView *view = _window.contentView;

    DropView *drop = [[DropView alloc] initWithFrame:NSMakeRect(20, 370, 420, 110)];
    __weak App *weak = self;
    drop.onFiles = ^(NSArray<NSURL *> *urls) { [weak addFiles:urls]; };
    [view addSubview:drop];

    _status = [NSTextField wrappingLabelWithString:@""];
    _status.frame = NSMakeRect(20, 318, 420, 36);
    _status.textColor = NSColor.secondaryLabelColor;
    [view addSubview:_status];

    _progress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20, 300, 420, 12)];
    _progress.indeterminate = NO;
    _progress.maxValue = 1;
    _progress.hidden = YES;
    [view addSubview:_progress];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 60, 420, 232)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    _table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    NSTableColumn *name = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    name.title = @"On your Kindle";
    name.width = 310;
    NSTableColumn *size = [[NSTableColumn alloc] initWithIdentifier:@"size"];
    size.title = @"Size";
    size.width = 80;
    [_table addTableColumn:name];
    [_table addTableColumn:size];
    _table.allowsMultipleSelection = YES;
    _table.dataSource = self;
    _table.delegate = self;
    scroll.documentView = _table;
    [view addSubview:scroll];

    [self button:@"Add books…" action:@selector(choose:) frame:NSMakeRect(14, 14, 112, 32)];
    _save = [self button:@"Save to Mac…" action:@selector(save:) frame:NSMakeRect(126, 14, 122, 32)];
    _refresh = [self button:@"Refresh" action:@selector(refresh:) frame:NSMakeRect(248, 14, 92, 32)];
    _eject = [self button:@"Eject" action:@selector(eject:) frame:NSMakeRect(346, 14, 100, 32)];
    _save.enabled = NO;

    [self makeLink];
    NSApp.servicesProvider = self;

    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSString *event in @[ NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification ])
        [center addObserver:self selector:@selector(volumesChanged:) name:event object:nil];

    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self volumesChanged:nil];
    if (_early.count) [self addFiles:_early];
    _early = nil;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }

- (void)applicationWillTerminate:(NSNotification *)note { [_link disconnect]; }

- (void)say:(NSString *)text { _status.stringValue = text; }

- (void)progress:(double)fraction {
    _progress.hidden = fraction >= 1;
    _progress.doubleValue = fraction;
}

- (BOOL)usb {
    return [NSFileManager.defaultManager
        fileExistsAtPath:[kVolume stringByAppendingPathComponent:@"system/version.txt"]];
}

- (void)volumesChanged:(NSNotification *)note {
    _eject.hidden = !self.usb;
    if (_working) return;
    if (self.usb) {
        [self refresh:nil];
    } else {
        _books = @[];
        [_table reloadData];
        [self say:@"Drop a book here, or right-click it in Finder and choose Send to "
                  @"Kindle. The Kindle has to be awake."];
    }
}

#pragma mark Jobs

- (void)add:(dispatch_block_t)job {
    [_jobs addObject:[job copy]];
    if (!_working) [self next];
}

- (void)next {
    if (!_jobs.count) {
        _working = NO;
        [_link rest];
        return;
    }
    _working = YES;
    if (!self.usb && !_link.isOpen) {
        [_link connect];
        return;
    }
    dispatch_block_t job = _jobs.firstObject;
    [_jobs removeObjectAtIndex:0];
    job();
}

- (void)stopped:(NSString *)reason {
    [_jobs removeAllObjects];
    _working = NO;
    [self progress:1];
    [self say:reason];
}

- (void)addFiles:(NSArray<NSURL *> *)urls {
    NSUInteger skipped = 0, taken = 0;
    for (NSURL *url in urls) {
        if (![BookTypes() containsObject:url.pathExtension.lowercaseString]) {
            skipped++;
            continue;
        }
        taken++;
        [self add:^{ [self sendFile:url]; }];
    }
    if (taken) [self add:^{ [self list:NO]; }];
    if (skipped && !taken) [self say:@"Those files are not books the Kindle can open."];
}

- (void)sendFile:(NSURL *)url {
    NSString *name = url.lastPathComponent;
    NSError *error = nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&error];
    if (!data) {
        [self say:error.localizedDescription];
        [self next];
        return;
    }
    if (self.usb) {
        NSURL *folder = [NSURL fileURLWithPath:kUSBBooks];
        [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES
                                                attributes:nil error:nil];
        [self say:[NSString stringWithFormat:@"Copying %@…", name]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *failure = nil;
            BOOL ok = [data writeToURL:FreeURL(folder, name) options:NSDataWritingAtomic error:&failure];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self say:ok ? [NSString stringWithFormat:@"Sent %@. Eject before unplugging.", name]
                             : failure.localizedDescription];
                [self next];
            });
        });
        return;
    }
    [self say:[NSString stringWithFormat:@"Sending %@ (%@)…", name, FileSize(data.length)]];
    NSDate *start = NSDate.date;
    [_link send:data name:name reply:^(NSDictionary *answer) {
        [self progress:1];
        if ([answer[@"ok"] boolValue]) {
            double seconds = MAX(-start.timeIntervalSinceNow, 0.01);
            [self say:[NSString stringWithFormat:@"Sent %@ in %.0f s (%@/s).", name, seconds,
                                                 FileSize((unsigned long long)(data.length / seconds))]];
        } else {
            [self say:[NSString stringWithFormat:@"%@: %@", name, answer[@"error"]]];
        }
        [self next];
    }];
}

- (void)list:(BOOL)announce {
    if (self.usb) {
        NSMutableArray *books = [NSMutableArray array];
        NSDirectoryEnumerator *files = [NSFileManager.defaultManager enumeratorAtPath:kUSBBooks];
        for (NSString *path in files) {
            if ([path.pathExtension isEqualToString:@"sdr"]) {
                [files skipDescendants];
                continue;
            }
            if ([path.lastPathComponent hasPrefix:@"."] ||
                ![BookTypes() containsObject:path.pathExtension.lowercaseString]) continue;
            [books addObject:@{ @"name" : path, @"size" : files.fileAttributes[NSFileSize] ?: @0 }];
        }
        [self show:books announce:announce];
        return;
    }
    [_link ask:@{ @"op" : @"list" } reply:^(NSDictionary *answer) {
        if ([answer[@"ok"] boolValue]) [self show:answer[@"books"] announce:announce];
        else {
            [self say:answer[@"error"]];
            [self next];
        }
    }];
}

- (void)show:(NSArray *)books announce:(BOOL)announce {
    _books = books;
    [_table reloadData];
    if (announce) [self say:self.usb ? @"Connected by USB cable." : @"Connected."];
    [self next];
}

- (void)refresh:(id)sender { [self add:^{ [self list:YES]; }]; }

- (void)choose:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = YES;
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK) [self addFiles:panel.URLs];
    }];
}

- (void)save:(id)sender {
    NSArray *chosen = [_books objectsAtIndexes:_table.selectedRowIndexes];
    if (!chosen.count) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.canCreateDirectories = YES;
    panel.prompt = @"Save here";
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK) return;
        for (NSDictionary *book in chosen)
            [self add:^{ [self fetch:book[@"name"] into:panel.URL]; }];
    }];
}

- (void)fetch:(NSString *)name into:(NSURL *)folder {
    NSURL *target = FreeURL(folder, name.lastPathComponent);
    [self say:[NSString stringWithFormat:@"Saving %@…", name.lastPathComponent]];
    void (^done)(NSData *, NSString *) = ^(NSData *body, NSString *error) {
        NSError *failure = nil;
        [self progress:1];
        if (body && ![body writeToURL:target options:NSDataWritingAtomic error:&failure])
            error = failure.localizedDescription;
        [self say:error ?: [NSString stringWithFormat:@"Saved %@.", target.lastPathComponent]];
        [self next];
    };
    if (self.usb) {
        NSError *failure = nil;
        NSData *body = [NSData dataWithContentsOfFile:[kUSBBooks stringByAppendingPathComponent:name]
                                              options:0 error:&failure];
        done(body, failure.localizedDescription);
    } else {
        [_link fetch:name done:done];
    }
}

- (void)eject:(id)sender {
    NSError *error = nil;
    if (![NSWorkspace.sharedWorkspace unmountAndEjectDeviceAtURL:[NSURL fileURLWithPath:kVolume]
                                                           error:&error])
        [self say:error.localizedDescription];
}

#pragma mark Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return (NSInteger)_books.count; }

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row {
    NSDictionary *book = _books[(NSUInteger)row];
    return [column.identifier isEqualToString:@"size"] ? FileSize([book[@"size"] unsignedLongLongValue])
                                                       : book[@"name"];
}

- (BOOL)tableView:(NSTableView *)table shouldEditTableColumn:(NSTableColumn *)column
              row:(NSInteger)row { return NO; }

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    _save.enabled = _table.selectedRowIndexes.count > 0;
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        App *delegate = [App new];
        app.delegate = delegate;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        [app run];
    }
    return 0;
}
