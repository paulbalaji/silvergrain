#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SGSliderRenderer : NSObject
+ (BOOL)prepareShader:(NSData *)source uniformSize:(NSUInteger)size NS_SWIFT_NAME(prepare(shader:uniformSize:));
+ (void)render:(NSData *)parameters width:(NSUInteger)width height:(NSUInteger)height
    completion:(void (^)(NSData * _Nullable))completion NS_SWIFT_ASYNC_NAME(render(_:width:height:));
/// Synchronous BGRA readback for the offscreen workspace test only.
+ (nullable NSData *)sample:(NSData *)parameters width:(NSUInteger)width height:(NSUInteger)height;
@end

NS_ASSUME_NONNULL_END
