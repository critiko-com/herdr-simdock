// Adapted from serve-sim's SimDuoHID, Copyright (c) Evan Bacon and contributors,
// Apache License 2.0 (LICENSE-APACHE-2.0). Modified for SimDock.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

@interface SimDockService : NSObject
@property(copy) NSDictionary *properties;
@end
@implementation SimDockService
- (id)propertyForKey:(NSString *)key forService:(id)service { return self.properties[key]; }
- (BOOL)setProperty:(id)value forKey:(NSString *)key forService:(id)service { return YES; }
- (id)copyEventMatching:(id)matching forService:(id)service { return nil; }
- (BOOL)setOutputEvent:(id)event forService:(id)service { return YES; }
- (void)notification:(uint32_t)type withProperty:(id)property forService:(id)service {}
@end

@interface CMAngle : NSObject
- (float)angleDegrees;
@end
@interface CMAngleManager : NSObject
- (void)startAngleUpdatesToQueue:(NSOperationQueue *)queue handler:(void (^)(CMAngle *))handler;
@end

typedef CFTypeRef (*VendorEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, const void *, CFIndex, uint32_t);
typedef CFTypeRef (*KeyEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, Boolean, uint32_t);
typedef CFTypeRef (*HandEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t,
                               double, double, double, double, double, Boolean, Boolean, uint32_t);
typedef CFTypeRef (*FingerEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                 double, double, double, double, double, Boolean, Boolean, uint32_t);
static VendorEvent vendorEvent;
static KeyEvent keyEvent;
typedef CFTypeRef (*TextEvent)(CFAllocatorRef, uint64_t, const uint8_t *, uint32_t, uint32_t, double, uint32_t);
static TextEvent textEvent;
static HandEvent handEvent;
static FingerEvent fingerEvent;
static void (*appendEvent)(CFTypeRef, CFTypeRef, uint32_t);
static void (*setInteger)(CFTypeRef, uint32_t, long);

enum { kDictionary = 0x01, kNumber = 0x04, kKey = 0x08, kString = 0x09, kLast = 0x80 };

static void head(NSMutableData *d, uint32_t count, uint8_t type) {
    uint32_t word = OSSwapHostToLittleInt32((count & 0xffffff) | (uint32_t)type << 24);
    [d appendBytes:&word length:4];
}

static void text(NSMutableData *d, const char *s, uint8_t type) {
    size_t n = strlen(s) + ((type & 0x7f) == kKey ? 1 : 0);
    head(d, (uint32_t)n, type);
    [d appendBytes:s length:n];
    [d increaseLengthBy:(4 - d.length % 4) % 4];
}

static NSMutableData *control(const char *source, const char *type) {
    NSMutableData *d = [NSMutableData data];
    head(d, 0xd3, 0);
    head(d, 4, kDictionary | kLast);
    text(d, "provider", kKey); text(d, "com.apple.Virtualization.VirtualMachines", kString);
    text(d, "source", kKey); text(d, source, kString);
    text(d, "type", kKey); text(d, type, kString);
    text(d, "value", kKey);
    return d;
}

static NSMutableArray *services;

static id makeService(uint32_t page, uint32_t usage, BOOL builtIn, NSDictionary *more) {
    id service = [[NSClassFromString(@"HIDVirtualEventService") alloc] init];
    if (!service) return nil;
    SimDockService *delegate = [SimDockService new];
    NSMutableDictionary *properties = [@{
        @"PrimaryUsagePage": @(page), @"PrimaryUsage": @(usage),
        @"DeviceUsagePairs": @[@{@"DeviceUsagePage": @(page), @"DeviceUsage": @(usage)}],
        @"Transport": @"CoreDevice", @"Product": @"SimDock", @"Built-In": @(builtIn),
        @"VendorID": @0, @"ProductID": @0, @"VersionNumber": @0, @"ReportInterval": @8000,
    } mutableCopy];
    [properties addEntriesFromDictionary:more ?: @{}];
    delegate.properties = properties;
    objc_setAssociatedObject(service, @selector(properties), delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id))objc_msgSend)(service, sel_registerName("setDelegate:"), delegate);
    ((void (*)(id, SEL, id))objc_msgSend)(service, sel_registerName("setDispatchQueue:"), dispatch_queue_create("simdock", NULL));
    ((void (*)(id, SEL))objc_msgSend)(service, sel_registerName("activate"));
    [services addObject:service];
    return service;
}

static NSDictionary *makeScreens(void) {
    NSMutableDictionary *screens = [NSMutableDictionary dictionary];
    for (id display in ((NSArray *(*)(id, SEL))objc_msgSend)(NSClassFromString(@"CADisplay"), sel_registerName("displays"))) {
        NSString *name = [display valueForKey:@"deviceName"], *uuid = [display valueForKey:@"uniqueId"];
        if ([name hasPrefix:@"primary"] && uuid) screens[name] = makeService(0x0d, 4, YES, @{@"displayUUID": uuid, @"Authenticated": @YES});
    }
    return screens;
}

static BOOL dispatch(id service, CFTypeRef event);

static NSData *unhex(const char *p) {
    NSMutableData *data = [NSMutableData data];
    for (unsigned byte; sscanf(p, "%2x", &byte) == 1; p += 2) { uint8_t one = byte; [data appendBytes:&one length:1]; }
    return data;
}

static BOOL clip(NSData *data, NSString *type) {
    dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_NOW);
    id board = [NSClassFromString(@"UIPasteboard") valueForKey:@"generalPasteboard"];
    if (!board || !data.length) return NO;
    ((void (*)(id, SEL, id, id))objc_msgSend)(board, sel_registerName("setData:forPasteboardType:"), data, type);
    return YES;
}

enum { kRange = 1, kTouch = 2, kPosition = 4, kDisplayIntegrated = 0xb0019 };

static BOOL touch(id screen, int phase, uint32_t edge, const double *at, int fingers) {
    uint64_t now = mach_absolute_time();
    BOOL down = phase != 2;
    uint32_t mask = (phase == 1 ? kPosition : kRange | kTouch) | edge;
    CFTypeRef hand = handEvent(NULL, now, 3, 0, 0, mask, 0, 0, 0, 0, 0, 0, down, down, 0);
    if (!hand) return NO;
    setInteger(hand, kDisplayIntegrated, 1);
    setInteger(hand, 4, 1);
    for (int i = 0; i < fingers; i++) {
        CFTypeRef finger = fingerEvent(NULL, now, i + 1, i + 2, mask, at[2 * i], at[2 * i + 1], 0, down ? 0.5 : 0, 0, down, down, 0);
        setInteger(finger, kDisplayIntegrated, 1);
        appendEvent(hand, finger, 0);
        CFRelease(finger);
    }
    return dispatch(screen, hand);
}

static BOOL dispatch(id service, CFTypeRef event) {
    if (!event) return NO;
    BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(service, sel_registerName("dispatchEvent:"), (__bridge id)event);
    CFRelease(event);
    return ok;
}

static BOOL sendControl(id motion, NSData *d) {
    return dispatch(motion, vendorEvent(NULL, mach_absolute_time(), 0xff61, 0x5b, 0, d.bytes, d.length, 0));
}

static BOOL sendAngle(id motion, double degrees) {
    NSMutableData *d = control("hinge-slider-control", "range");
    head(d, 0x3f, kNumber | kLast);
    [d appendBytes:&degrees length:sizeof degrees];
    return sendControl(motion, d);
}

static void say(NSString *line) {
    NSData *d = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    write(STDOUT_FILENO, d.bytes, d.length);
}

static id watchHinge(void) {
    dlopen("/System/Library/Frameworks/CoreMotion.framework/CoreMotion", RTLD_NOW);
    CMAngleManager *manager = [NSClassFromString(@"CMAngleManager") new];
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 1;
    __block double last = -10;
    [manager startAngleUpdatesToQueue:queue handler:^(CMAngle *sample) {
        double degrees = sample.angleDegrees;
        if (!isfinite(degrees) || degrees < 0 || degrees > 180 || fabs(degrees - last) < 0.5) return;
        last = degrees;
        say([NSString stringWithFormat:@"angle %.1f", degrees]);
    }];
    return manager;
}

int main(void) {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/HID.framework/HID", RTLD_NOW);
        void *io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        vendorEvent = dlsym(io, "IOHIDEventCreateVendorDefinedEvent");
        keyEvent = dlsym(io, "IOHIDEventCreateKeyboardEvent");
        handEvent = dlsym(io, "IOHIDEventCreateDigitizerEvent");
        fingerEvent = dlsym(io, "IOHIDEventCreateDigitizerFingerEvent");
        textEvent = dlsym(io, "IOHIDEventCreateUnicodeEvent");
        appendEvent = dlsym(io, "IOHIDEventAppendEvent");
        setInteger = dlsym(io, "IOHIDEventSetIntegerValue");
        if (!vendorEvent || !keyEvent || !handEvent || !fingerEvent || !appendEvent || !setInteger) return 1;
        services = [NSMutableArray array];
        id motion = makeService(0xff61, 0x5b, NO, nil), buttons = makeService(0x0b, 1, YES, @{@"Authenticated": @YES});
        __block id keyboard = nil;
        NSDictionary *screens = makeScreens();
        id (^keys)(void) = ^{
            if (!keyboard) { keyboard = makeService(1, 6, NO, @{@"Authenticated": @YES}); usleep(300000); }
            return keyboard;
        };
        if (!motion || !buttons || !screens.count) return 1;
        id hinge = watchHinge();
        usleep(300000);

        say(@"ready");
        char *buffer = NULL;
        size_t size = 0;
        while (getline(&buffer, &size, stdin) > 0) {
            @autoreleasepool {
                BOOL ok = NO;
                double from, to, ms, at[4];
                unsigned a, b, c;
                char name[64];
                char *line = NULL;
                unsigned long request = strtoul(buffer, &line, 10);
                int n = sscanf(line, " touch %63s %u %u %lf %lf %lf %lf", name, &a, &b, &at[0], &at[1], &at[2], &at[3]);
                if (n >= 5) {
                    id screen = screens[@(name)];
                    ok = screen && a <= 2 && touch(screen, a, b, at, n == 7 ? 2 : 1);
                } else if (sscanf(line, " sweep %lf %lf %lf", &from, &to, &ms) == 3 && from >= 0 && from <= 180 && to >= 0 && to <= 180 && ms >= 0 && ms <= 1500) {
                    int steps = MAX(1, (int)(ms / 16));
                    ok = YES;
                    for (int i = 1; i <= steps && ok; i++) {
                        double left = 1 - (double)i / steps;
                        ok = sendAngle(motion, from + (to - from) * (1 - left * left * left));
                        if (i < steps) usleep(16000);
                    }
                } else if (sscanf(line, " orientation %u", &a) == 1 && a >= 1 && a <= 4) {
                    const char *names[] = {"portrait", "pud", "landscape-left", "landscape-right"};
                    NSMutableData *d = control("orientation-picker-control", "enum");
                    text(d, names[a - 1], kString | kLast);
                    ok = sendControl(motion, d);
                } else if (textEvent && !strncmp(line, " text ", 6)) {
                    NSData *text = unhex(line + 6);
                    ok = text.length && dispatch(keys(), textEvent(NULL, mach_absolute_time(), text.bytes, (uint32_t)text.length, 0, 1, 0));
                } else if (sscanf(line, " clip %63s %n", name, &n) == 1) {
                    ok = clip(unhex(line + n), @(name));
                } else if (sscanf(line, " key %u %u %u", &a, &b, &c) == 3 && a <= 0xffff && b <= 0xffff && c <= 1) {
                    ok = dispatch(a == 7 ? keys() : buttons, keyEvent(NULL, mach_absolute_time(), a, b, c, 0));
                }
                if (request) say([NSString stringWithFormat:@"%s %lu", ok ? "OK" : "ERROR", request]);
            }
        }
        (void)hinge;
        for (id service in services) ((void (*)(id, SEL))objc_msgSend)(service, sel_registerName("cancel"));
        usleep(100000);
        _exit(0);
    }
}
