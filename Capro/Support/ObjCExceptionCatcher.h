#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a block and catches Objective-C exceptions (which Swift cannot catch).
/// Returns nil if all went well, or a description of the exception.
@interface ObjCExceptionCatcher : NSObject
+ (nullable NSString *)catching:(NS_NOESCAPE void (^)(void))block;
@end

NS_ASSUME_NONNULL_END
