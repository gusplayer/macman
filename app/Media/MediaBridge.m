// What is playing on this Mac (Spotify, a YouTube tab, any app that tells macOS), for the island.
//
// Since macOS 15.4 only Apple's own programs may read it, so this library is loaded by the system's
// perl (NowPlaying.swift) in a process of its own, with no permissions. It sleeps until macOS says
// that something changed. One JSON per line on stdout; play, pause, next, previous and seek on stdin.
// It ends when stdin closes, that is, with the app. All private API: anything may be missing.

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

typedef void (*GetInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*Register)(dispatch_queue_t);
typedef Boolean (*Send)(unsigned, CFDictionaryRef);
typedef void (*SetElapsed)(double);

static GetInfo getInfo;
static GetPlaying getPlaying;
static Send sendCommand;
static SetElapsed setElapsed;
static dispatch_queue_t queue;
static NSData *lastLine, *lastArt;
static NSString *artID = @"";
static int artCount;
static BOOL pending;

static id value(id object, NSString *key) {
    @try { return [object valueForKey:key]; } @catch (NSException *e) { return nil; }
}

static NSString *text(id v) {
    if (![v isKindOfClass:NSString.class]) return @"";
    NSString *s = [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length > 300 ? [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:300].location] : s;
}

static double number(id v) {
    double d = [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
    return isfinite(d) ? d : 0;
}

// Any web page can set its own picture: it is decoded here, and only a copy of its own reaches the app.
static NSData *thumbnail(NSData *art) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)art, NULL);
    if (!src) return nil;
    NSDictionary *o = @{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @672,
                        (id)kCGImageSourceCreateThumbnailWithTransform: @YES};
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)o);
    CFRelease(src);
    if (!img) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
    BOOL ok = NO;
    if (dst) { CGImageDestinationAddImage(dst, img, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @0.85}); ok = CGImageDestinationFinalize(dst); CFRelease(dst); }
    CGImageRelease(img);
    return ok ? out : nil;
}

static void emit(NSDictionary *info, BOOL playing) {
    NSString *(^key)(NSString *) = ^(NSString *k) { return [@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]; };
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"playing"] = @(playing);
    d[@"title"] = text(info[key(@"Title")]);
    d[@"artist"] = text(info[key(@"Artist")]);
    d[@"album"] = text(info[key(@"Album")]);
    d[@"duration"] = @(number(info[key(@"Duration")]));
    d[@"elapsed"] = @(number(info[key(@"ElapsedTime")]));
    id rate = info[key(@"PlaybackRate")], at = info[key(@"Timestamp")];
    d[@"rate"] = @(rate ? number(rate) : 1);
    if ([at isKindOfClass:NSDate.class]) d[@"at"] = @([at timeIntervalSince1970]);

    Class request = NSClassFromString(@"MRNowPlayingRequest");
    id client = value(value(request, @"localNowPlayingPlayerPath"), @"client");
    // Safari plays in a helper process: its parent is the app the user knows
    NSString *app = text(value(client, @"parentApplicationBundleIdentifier"));
    d[@"app"] = app.length ? app : text(value(client, @"bundleIdentifier"));
    NSMutableArray *can = [NSMutableArray array];
    id commands = value(request, @"localSupportedCommands");
    if ([commands isKindOfClass:NSArray.class]) for (id c in commands) {
        unsigned n = (unsigned)number(value(c, @"command"));
        if ([value(c, @"enabled") boolValue] && (n == 4 || n == 5 || n == 24)) [can addObject:n == 4 ? @"next" : n == 5 ? @"previous" : @"seek"];
    }
    d[@"can"] = [can sortedArrayUsingSelector:@selector(compare:)];

    // the picture is only sent when it is another one
    NSData *art = info[key(@"ArtworkData")], *small = nil;
    if (![art isKindOfClass:NSData.class] || !art.length) { lastArt = nil; artID = @""; }
    else if (![art isEqual:lastArt]) {
        lastArt = art;
        small = thumbnail(art);
        artID = small ? [NSString stringWithFormat:@"%d", ++artCount] : @"";
    }
    d[@"artID"] = artID;
    if (small) d[@"art"] = [small base64EncodedStringWithOptions:0];

    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingSortedKeys error:nil] mutableCopy];
    if (!line || [line isEqual:lastLine]) return;
    lastLine = [line copy];
    [line appendBytes:"\n" length:1];
    const char *p = line.bytes;
    for (size_t left = line.length; left > 0;) {
        ssize_t n = write(1, p, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) exit(0);          // the app is gone
        p += n; left -= n;
    }
}

static void readNow(void) {
    getPlaying(queue, ^(Boolean playing) {
        getInfo(queue, ^(CFDictionaryRef info) { @autoreleasepool { emit((__bridge NSDictionary *)info, playing); } });
    });
}

// one change comes as several notifications
static void changed(void) {
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), queue, ^{ pending = NO; readNow(); });
}

static void order(NSString *name) {
    if ([name hasPrefix:@"seek "]) {
        double s = [name substringFromIndex:5].doubleValue;
        if (setElapsed && isfinite(s) && s >= 0) { setElapsed(s); changed(); }
        return;
    }
    NSNumber *n = @{@"play": @0, @"pause": @1, @"next": @4, @"previous": @5}[name];
    if (n && sendCommand) { sendCommand(n.unsignedIntValue, NULL); changed(); }
}

__attribute__((visibility("default"))) void macman_media(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    getInfo = h ? dlsym(h, "MRMediaRemoteGetNowPlayingInfo") : NULL;
    getPlaying = h ? dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") : NULL;
    sendCommand = h ? dlsym(h, "MRMediaRemoteSendCommand") : NULL;
    setElapsed = h ? dlsym(h, "MRMediaRemoteSetElapsedTime") : NULL;
    Register reg = h ? dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications") : NULL;
    if (!getInfo || !getPlaying || !reg) exit(3);
    signal(SIGPIPE, SIG_IGN);
    queue = dispatch_queue_create("io.github.gusplayer.mac-care.media", DISPATCH_QUEUE_SERIAL);

    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { dispatch_async(queue, ^{ changed(); }); }];
    reg(queue);

    static NSMutableData *input;
    input = [NSMutableData data];
    dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, queue);
    dispatch_source_set_event_handler(in, ^{
        char buf[256];
        ssize_t n = read(0, buf, sizeof buf);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) return;
        if (n <= 0) exit(0);
        [input appendBytes:buf length:n];
        for (const char *nl; (nl = memchr(input.bytes, '\n', input.length));) {
            NSUInteger len = nl - (const char *)input.bytes;
            NSString *s = [[NSString alloc] initWithBytes:input.bytes length:len encoding:NSUTF8StringEncoding];
            [input replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:NULL length:0];
            if (s) order(s);
        }
        if (input.length > 256) input.length = 0;
    });
    dispatch_resume(in);
    dispatch_async(queue, ^{ readNow(); });
    dispatch_main();
}
