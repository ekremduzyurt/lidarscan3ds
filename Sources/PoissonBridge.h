#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the bundled PoissonRecon solver on interleaved float32 xyz/normal samples.
/// Returned NSData is: uint32 vertexCount, uint32 triangleCount, vertices xyz, triangle indices.
@interface PoissonBridge : NSObject
+ (nullable NSData *)reconstructSamples:(NSData *)samples depth:(NSInteger)depth;
@end

NS_ASSUME_NONNULL_END
