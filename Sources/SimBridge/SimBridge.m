#import "SimBridge.h"
#import <AppKit/AppKit.h>
#import <objc/message.h>
#include <dlfcn.h>

// Private API, reached through the runtime. The recipe is from auto-mobile issue #19021 (tree) and idb/AXe (HID);
// the touch call's arguments were read from Xcode 27's SimulatorKit.
#define MSG(ret, ...) ((ret (*)(__VA_ARGS__))objc_msgSend)
typedef void *(*ButtonMessage)(int source, int direction, int target);
typedef void *(*KeyMessage)(int usage, int direction);
typedef void *(*TouchMessage)(CGPoint *point, CGPoint *second, int target, long eventType, int edge, double width, double height);

static id Get(id object, NSString *selector) {
    SEL s = NSSelectorFromString(selector);
    if (![object respondsToSelector:s]) return nil;
    @try { return MSG(id, id, SEL)(object, s); } @catch (id e) { return nil; }
}

@interface SimNode ()
@property(strong) id element;
@property(readwrite) NSString *role, *subrole, *label, *value, *identifier;
@property(readwrite) CGRect frame;
@property(readwrite) BOOL focused;
@end
@implementation SimNode
@end

@interface SimBridge ()
@property(strong) id device, translator, hid;
@property(strong) NSString *token;
@property(strong) dispatch_queue_t queue;
@property ButtonMessage button;
@property KeyMessage keyMessage;
@property TouchMessage touch;
@end

@implementation SimBridge

- (nullable instancetype)initWithUDID:(NSString *)udid developerDir:(NSString *)developerDir error:(NSError **)error {
    if (!(self = [super init])) return nil;
    NSError *(^fail)(NSString *) = ^(NSString *why) { return [NSError errorWithDomain:@"SimBridge" code:1 userInfo:@{NSLocalizedDescriptionKey: why}]; };
    dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation", RTLD_NOW);
    void *kit = dlopen([developerDir stringByAppendingPathComponent:@"../SharedFrameworks/SimulatorKit.framework/SimulatorKit"].UTF8String, RTLD_NOW);
    if (!kit) { if (error) *error = fail(@"SimulatorKit not found next to DEVELOPER_DIR"); return nil; }
    _button = (ButtonMessage)dlsym(kit, "IndigoHIDMessageForButton");
    _keyMessage = (KeyMessage)dlsym(kit, "IndigoHIDMessageForKeyboardArbitrary");
    _touch = (TouchMessage)dlsym(kit, "IndigoHIDMessageForMouseNSEvent");

    id context = MSG(id, id, SEL, id, id)(NSClassFromString(@"SimServiceContext"), NSSelectorFromString(@"sharedServiceContextForDeveloperDir:error:"), developerDir, nil);
    id set = MSG(id, id, SEL, id)(context, NSSelectorFromString(@"defaultDeviceSetWithError:"), nil);
    for (id d in Get(set, @"devices")) if ([[Get(d, @"UDID") UUIDString] isEqualToString:udid.uppercaseString]) _device = d;
    if (!_device) { if (error) *error = fail([NSString stringWithFormat:@"no simulator %@", udid]); return nil; }
    if (MSG(long, id, SEL)(_device, NSSelectorFromString(@"state")) != 3) { if (error) *error = fail(@"the simulator is not booted"); return nil; }

    id type = Get(_device, @"deviceType");
    CGSize pixels = MSG(CGSize, id, SEL)(type, NSSelectorFromString(@"mainScreenSize"));
    _scale = MSG(float, id, SEL)(type, NSSelectorFromString(@"mainScreenScale"));
    _screenSize = CGSizeMake(pixels.width / _scale, pixels.height / _scale);

    NSError *hidError = nil;
    _hid = MSG(id, id, SEL, id, NSError **)([NSClassFromString(@"SimulatorKit.SimDeviceLegacyHIDClient") alloc], NSSelectorFromString(@"initWithDevice:error:"), _device, &hidError);
    if (!_hid) { if (error) *error = hidError ?: fail(@"no HID client"); return nil; }
    usleep(300000);   // the first event after connecting is dropped without a moment's wait

    _queue = dispatch_queue_create("SimBridge", DISPATCH_QUEUE_SERIAL);
    _token = NSUUID.UUID.UUIDString;
    _translator = MSG(id, id, SEL)(NSClassFromString(@"AXPTranslator"), NSSelectorFromString(@"sharedInstance"));
    MSG(void, id, SEL, id)(_translator, NSSelectorFromString(@"setBridgeTokenDelegate:"), self);
    MSG(void, id, SEL, BOOL)(_translator, NSSelectorFromString(@"setSupportsDelegateTokens:"), YES);
    MSG(void, id, SEL, BOOL)(_translator, NSSelectorFromString(@"setAccessibilityEnabled:"), YES);
    return self;
}

#pragma mark Translator delegate: every accessibility request goes to the simulator.

- (id)accessibilityTranslationDelegateBridgeCallbackWithToken:(NSString *)token {
    __weak SimBridge *weakSelf = self;
    return ^id(id request) {
        SimBridge *bridge = weakSelf;
        __block id response = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        MSG(void, id, SEL, id, id, id)(bridge.device, NSSelectorFromString(@"sendAccessibilityRequestAsync:completionQueue:completionHandler:"),
                                       request, bridge.queue, ^(id r) { response = r; dispatch_semaphore_signal(done); });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        return response ?: [NSClassFromString(@"AXPTranslatorResponse") new];
    };
}
- (CGRect)accessibilityTranslationConvertPlatformFrameToSystem:(CGRect)rect withToken:(NSString *)token { return rect; }
- (id)accessibilityTranslationRootParentWithToken:(NSString *)token { return nil; }

#pragma mark Reading

- (NSArray<SimNode *> *)nodes {
    for (int attempt = 0; attempt < 5; attempt++) {
        id app = MSG(id, id, SEL, unsigned, id)(_translator, NSSelectorFromString(@"frontmostApplicationWithDisplayId:bridgeDelegateToken:"), 0, _token);
        if (app) {
            MSG(void, id, SEL, id)(app, NSSelectorFromString(@"setBridgeDelegateToken:"), _token);
            id root = MSG(id, id, SEL, id)(_translator, NSSelectorFromString(@"macPlatformElementFromTranslation:"), app);
            NSMutableArray *out = [NSMutableArray array];
            [self walk:root depth:0 into:out];
            if (out.count > 1) { [self fillGaps:out]; return out; }
        }
        usleep(300000);   // right after a launch the app is not ready yet
    }
    return @[];
}

- (void)walk:(id)element depth:(int)depth into:(NSMutableArray *)out {
    if (depth > 60) return;
    id translation = Get(element, @"translation");
    if (translation) MSG(void, id, SEL, id)(translation, NSSelectorFromString(@"setBridgeDelegateToken:"), _token);
    SimNode *node = [SimNode new];
    node.element = element;
    node.role = [Get(element, @"accessibilityRole") description] ?: @"";
    node.subrole = [Get(element, @"accessibilitySubrole") description] ?: @"";
    node.label = [Get(element, @"accessibilityLabel") description] ?: @"";
    node.value = [Get(element, @"accessibilityValue") description] ?: @"";
    node.identifier = [Get(element, @"accessibilityIdentifier") description] ?: @"";
    node.frame = MSG(NSRect, id, SEL)(element, @selector(accessibilityFrame));
    if ([element respondsToSelector:@selector(isAccessibilityFocused)]) node.focused = MSG(BOOL, id, SEL)(element, @selector(isAccessibilityFocused));
    [out addObject:node];
    for (id child in Get(element, @"accessibilityChildren")) [self walk:child depth:depth + 1 into:out];
}

/// Web pages and other remote views are missing from the app's tree; hit-testing reaches them (as AXe does). Points on a
/// grid that no element covers yet are hit-tested, and whatever is there is added with its children.
- (void)fillGaps:(NSMutableArray<SimNode *> *)out {
    NSSet *containers = [NSSet setWithArray:@[@"AXApplication", @"AXGroup", @"AXScrollArea", @"AXWindow", @""]];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *(^key)(SimNode *) = ^(SimNode *n) { return [NSString stringWithFormat:@"%@|%@|%.0f,%.0f", n.role, n.label, NSMidX(n.frame), NSMidY(n.frame)]; };
    for (SimNode *n in out) [seen addObject:key(n)];
    for (double y = 20; y < _screenSize.height; y += 36) {
        for (double x = _screenSize.width / 6; x < _screenSize.width; x += _screenSize.width / 3) {
            BOOL covered = NO;
            for (SimNode *n in out) if (![containers containsObject:n.role] && NSPointInRect(NSMakePoint(x, y), n.frame)) { covered = YES; break; }
            if (covered) continue;
            id hit = MSG(id, id, SEL, CGPoint, unsigned, id)(_translator, NSSelectorFromString(@"objectAtPoint:displayId:bridgeDelegateToken:"), CGPointMake(x, y), 0, _token);
            if (!hit) continue;
            MSG(void, id, SEL, id)(hit, NSSelectorFromString(@"setBridgeDelegateToken:"), _token);
            NSMutableArray *found = [NSMutableArray array];
            [self walk:MSG(id, id, SEL, id)(_translator, NSSelectorFromString(@"macPlatformElementFromTranslation:"), hit) depth:0 into:found];
            for (SimNode *n in found) {
                NSString *k = key(n);
                if ([containers containsObject:n.role] && n.label.length == 0) continue;
                if (NSWidth(n.frame) <= 0 || [seen containsObject:k]) continue;
                [seen addObject:k];
                [out addObject:n];
            }
        }
    }
}

- (BOOL)press:(SimNode *)node { return MSG(BOOL, id, SEL)(node.element, @selector(accessibilityPerformPress)); }

- (BOOL)setValue:(NSString *)value of:(SimNode *)node {
    if (![node.element respondsToSelector:@selector(setAccessibilityValue:)]) return NO;
    MSG(void, id, SEL, id)(node.element, @selector(setAccessibilityValue:), value);
    return YES;
}

#pragma mark Input

- (void)send:(void *)message {
    if (!message) return;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    MSG(void, id, SEL, void *, BOOL, id, id)(_hid, NSSelectorFromString(@"sendWithMessage:freeWhenDone:completionQueue:completion:"),
                                            message, YES, _queue, ^(NSError *e) { dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
}

- (void)touchAlong:(NSArray<NSValue *> *)points holdSeconds:(double)hold {
    if (points.count == 0) return;
    double w = _screenSize.width, h = _screenSize.height;
    CGPoint p = points.firstObject.pointValue;
    [self send:_touch(&p, NULL, 0x32, NSEventTypeLeftMouseDown, 0, w, h)];
    usleep((useconds_t)(hold * 1e6));
    for (NSUInteger i = 1; i < points.count; i++) {
        usleep(17000);   // SimulatorKit drops drags closer together than 16 ms
        p = points[i].pointValue;
        [self send:_touch(&p, NULL, 0x32, NSEventTypeLeftMouseDragged, 0, w, h)];
    }
    [self send:_touch(&p, NULL, 0x32, NSEventTypeLeftMouseUp, 0, w, h)];
}

- (void)pressHome {
    [self send:_button(0x0, 1, 0x33)];
    usleep(100000);
    [self send:_button(0x0, 2, 0x33)];
}

- (void)key:(int)usage modifier:(int)modifier {
    if (modifier) [self send:_keyMessage(modifier, 1)];
    [self send:_keyMessage(usage, 1)];
    [self send:_keyMessage(usage, 2)];
    if (modifier) [self send:_keyMessage(modifier, 2)];
}

@end
