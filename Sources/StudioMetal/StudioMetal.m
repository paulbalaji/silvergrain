#import "StudioMetal.h"
#import <Metal/Metal.h>

static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> pipeline;
static NSUInteger uniformSize;
static id<MTLTexture> spare;

static BOOL encodeSlider(id<MTLCommandBuffer> buffer, id<MTLTexture> texture, NSData *parameters) {
    if (!pipeline || parameters.length != uniformSize) return NO;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return NO;
    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentBytes:parameters.bytes length:parameters.length atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    return YES;
}

@implementation SGSliderRenderer

+ (BOOL)prepareShader:(NSData *)source uniformSize:(NSUInteger)size {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !size || size > 4096) return;
        NSString *text = [[NSString alloc] initWithData:source encoding:NSUTF8StringEncoding];
        if (!text.length) return;
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:text options:nil error:&error];
        if (!library) { NSLog(@"Slider shader unavailable: %@", error); return; }
        MTLRenderPipelineDescriptor *descriptor = [[MTLRenderPipelineDescriptor alloc] init];
        descriptor.vertexFunction = [library newFunctionWithName:@"sliderVertex"];
        descriptor.fragmentFunction = [library newFunctionWithName:@"sliderFragment"];
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
        if (!pipeline) { NSLog(@"Slider pipeline unavailable: %@", error); return; }
        queue = [device newCommandQueue];
        uniformSize = size;
    });
    return queue != nil && pipeline != nil && size == uniformSize;
}

static id<MTLTexture> target(NSUInteger width, NSUInteger height) {
    if (!width || !height || width > 4096 || height > 256) return nil;
    // A drag normally redraws the same size. Reuse one surface across the
    // inspector, only after its previous command completed and pixels were read.
    @synchronized (queue) {
        if (spare.width == width && spare.height == height) {
            id<MTLTexture> result = spare;
            spare = nil;
            return result;
        }
    }
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
        width:width height:height mipmapped:NO];
    descriptor.storageMode = MTLStorageModeShared;
    descriptor.usage = MTLTextureUsageRenderTarget;
    return [queue.device newTextureWithDescriptor:descriptor];
}

static NSData *pixels(id<MTLTexture> texture) {
    NSUInteger width = texture.width, height = texture.height;
    NSMutableData *bytes = [NSMutableData dataWithLength:width * height * 4];
    [texture getBytes:bytes.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height)
          mipmapLevel:0];
    @synchronized (queue) { spare = texture; }
    return bytes;
}

+ (void)render:(NSData *)parameters width:(NSUInteger)width height:(NSUInteger)height
    completion:(void (^)(NSData * _Nullable))completion {
    id<MTLTexture> texture = target(width, height);
    id<MTLCommandBuffer> buffer = queue.commandBuffer;
    if (!texture || !encodeSlider(buffer, texture, parameters)) { completion(nil); return; }
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        completion(completed.status == MTLCommandBufferStatusCompleted ? pixels(texture) : nil);
    }];
    [buffer commit];
}

+ (NSData *)sample:(NSData *)parameters width:(NSUInteger)width height:(NSUInteger)height {
    id<MTLTexture> texture = target(width, height);
    id<MTLCommandBuffer> buffer = queue.commandBuffer;
    if (!texture || !encodeSlider(buffer, texture, parameters)) return nil;
    [buffer commit];
    [buffer waitUntilCompleted];
    return buffer.status == MTLCommandBufferStatusCompleted ? pixels(texture) : nil;
}

@end
