#import <Foundation/Foundation.h>

@interface CTMessageCenter : NSObject
+ (id)sharedMessageCenter;
- (BOOL)sendSMSWithText:(id)text serviceCenter:(id)center toAddress:(id)address;
@end
