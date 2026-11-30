#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import "Headers.h"

extern CFNotificationCenterRef CFNotificationCenterGetDistributedCenter(void);

static void CLLog(NSString *line) {
	NSString *path = @"/var/jb/var/mobile/clsms.log";
	NSString *entry = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], line];
	NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
	if (!fh) {
		[entry writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
		return;
	}
	[fh seekToEndOfFile];
	[fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
	[fh closeFile];
}

static void CLSMSReceived(CFNotificationCenterRef center, void *observer, CFStringRef name,
                          const void *object, CFDictionaryRef userInfo) {
	NSDictionary *info = (__bridge NSDictionary *)userInfo;
	NSString *text = info[@"message"];
	NSString *address = info[@"address"];
	if (![text isKindOfClass:[NSString class]] || ![address isKindOfClass:[NSString class]]) return;
	BOOL ok = [[CTMessageCenter sharedMessageCenter] sendSMSWithText:text serviceCenter:nil toAddress:address];
	CLLog([NSString stringWithFormat:@"sms to=%@ chars=%lu result=%d", address, (unsigned long)text.length, ok]);
}

static id CLCallCenter(void) {
	Class cls = NSClassFromString(@"TUCallCenter");
	if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
		return [cls performSelector:@selector(sharedInstance)];
	}
	return nil;
}

static void CLHangup(void) {
	id center = CLCallCenter();
	SEL sel = NSSelectorFromString(@"disconnectAllCalls");
	if (center && [center respondsToSelector:sel]) {
		[center performSelector:sel];
		CLLog(@"hangup requested");
	} else {
		CLLog(@"hangup unavailable");
	}
}

static void CLCallReceived(CFNotificationCenterRef center, void *observer, CFStringRef name,
                           const void *object, CFDictionaryRef userInfo) {
	NSDictionary *info = (__bridge NSDictionary *)userInfo;
	NSString *address = info[@"address"];
	NSNumber *seconds = info[@"seconds"];
	if (![address isKindOfClass:[NSString class]]) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		Class requestClass = NSClassFromString(@"TUDialRequest");
		id callCenter = CLCallCenter();
		SEL dial = NSSelectorFromString(@"dialWithRequest:");
		SEL initURL = NSSelectorFromString(@"initWithURL:");
		if (!requestClass || !callCenter || ![callCenter respondsToSelector:dial]) {
			CLLog(@"call unavailable: telephony classes missing");
			return;
		}
		NSURL *url = [NSURL URLWithString:[@"tel:" stringByAppendingString:address]];
		id request = [requestClass alloc];
		if (![request respondsToSelector:initURL]) {
			CLLog(@"call unavailable: TUDialRequest initWithURL missing");
			return;
		}
		request = [request performSelector:initURL withObject:url];
		[callCenter performSelector:dial withObject:request];
		CLLog([NSString stringWithFormat:@"call dialed to=%@", address]);
		double limit = [seconds isKindOfClass:[NSNumber class]] ? seconds.doubleValue : 30.0;
		if (limit < 5.0) limit = 5.0;
		if (limit > 120.0) limit = 120.0;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)),
		               dispatch_get_main_queue(), ^{ CLHangup(); });
	});
}

static void CLHangupReceived(CFNotificationCenterRef center, void *observer, CFStringRef name,
                             const void *object, CFDictionaryRef userInfo) {
	dispatch_async(dispatch_get_main_queue(), ^{ CLHangup(); });
}

__attribute__((constructor)) static void CLSMSInit(void) {
	CFNotificationCenterRef c = CFNotificationCenterGetDistributedCenter();
	CFNotificationCenterAddObserver(c, NULL, CLSMSReceived, CFSTR("CLSMS"), NULL,
		CFNotificationSuspensionBehaviorDeliverImmediately);
	CFNotificationCenterAddObserver(c, NULL, CLCallReceived, CFSTR("CLCALL"), NULL,
		CFNotificationSuspensionBehaviorDeliverImmediately);
	CFNotificationCenterAddObserver(c, NULL, CLHangupReceived, CFSTR("CLHANGUP"), NULL,
		CFNotificationSuspensionBehaviorDeliverImmediately);
	dlopen("/System/Library/PrivateFrameworks/TelephonyUtilities.framework/TelephonyUtilities", RTLD_LAZY);
	CLLog(@"CLSMS tweak loaded");
}
