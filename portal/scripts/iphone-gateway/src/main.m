#include <stdio.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

extern CFNotificationCenterRef CFNotificationCenterGetDistributedCenter(void);

int main(int argc, char **argv) {
	if (argc != 3) {
		printf("Usage: clsms message number\n Phone number must be prefixed with +1 (or country code)\n");
		return 1;
	}
	printf("Sending...\n");
	CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(), CFSTR("CLSMS"), NULL,
		(__bridge CFDictionaryRef) @{@"message" : [NSString stringWithUTF8String:argv[1]],
		                             @"address" : [NSString stringWithUTF8String:argv[2]]}, true);
	return 0;
}
