#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

extern CFNotificationCenterRef CFNotificationCenterGetDistributedCenter(void);

int main(int argc, char **argv) {
	if (argc == 2 && strcmp(argv[1], "hangup") == 0) {
		CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(),
			CFSTR("CLHANGUP"), NULL, NULL, true);
		printf("Hangup requested\n");
		return 0;
	}
	if (argc < 2 || argc > 3) {
		printf("Usage: clcall +15555555555 [seconds]\n       clcall hangup\n");
		return 1;
	}
	int seconds = argc == 3 ? atoi(argv[2]) : 30;
	if (seconds < 5) seconds = 5;
	if (seconds > 120) seconds = 120;
	printf("Calling...\n");
	CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(), CFSTR("CLCALL"), NULL,
		(__bridge CFDictionaryRef) @{@"address" : [NSString stringWithUTF8String:argv[1]],
		                             @"seconds" : @(seconds)}, true);
	return 0;
}
