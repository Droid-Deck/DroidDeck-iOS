// Metal and MetalFX as newer iOS versions have them, for our older iPhone SDK. Classes are looked up when they are used, so nothing here is linked.
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
@protocol MTLAllocation <NSObject>
@property (readonly) NSUInteger allocatedSize;
@end
@protocol MTLResidencySet <NSObject>
@property (readonly) uint64_t allocatedSize;
@property (readonly) NSUInteger allocationCount;
- (void)requestResidency;
- (void)endResidency;
- (void)addAllocation:(id<MTLAllocation>)one;
- (void)addAllocations:(const id<MTLAllocation> *)all count:(NSUInteger)count;
- (void)removeAllocation:(id<MTLAllocation>)one;
- (void)removeAllocations:(const id<MTLAllocation> *)all count:(NSUInteger)count;
- (void)removeAllAllocations;
- (void)commit;
@end
@interface MTLResidencySetDescriptor : NSObject
@property (copy) NSString *label;
@property NSUInteger initialCapacity;
@end
@protocol NewerMTLDevice
- (uint64_t)recommendedMaxWorkingSetSize;
- (id<MTLResidencySet>)newResidencySetWithDescriptor:(MTLResidencySetDescriptor *)descriptor error:(NSError **)error;
@end
@protocol MTLFXFrameInterpolator <NSObject>
@property (readonly) MTLTextureUsage colorTextureUsage, outputTextureUsage, depthTextureUsage, motionTextureUsage;
@property (nonatomic, retain) id<MTLTexture> colorTexture, prevColorTexture, depthTexture, motionTexture, outputTexture;
@property float motionVectorScaleX, motionVectorScaleY, deltaTime, nearPlane, farPlane, fieldOfView, aspectRatio, jitterOffsetX, jitterOffsetY;
@property BOOL shouldResetHistory;
- (void)encodeToCommandBuffer:(id<MTLCommandBuffer>)commands;
@end
@interface MTLFXFrameInterpolatorDescriptor : NSObject
@property MTLPixelFormat colorTextureFormat, outputTextureFormat, depthTextureFormat, motionTextureFormat, uiTextureFormat;
@property NSUInteger inputWidth, inputHeight, outputWidth, outputHeight;
+ (BOOL)supportsDevice:(id<MTLDevice>)device;
- (id<MTLFXFrameInterpolator>)newFrameInterpolatorWithDevice:(id<MTLDevice>)device;
@end
@interface MTLMeshRenderPipelineDescriptor (Newer)
@property (copy) MTLLinkedFunctions *objectLinkedFunctions, *meshLinkedFunctions;
@end
