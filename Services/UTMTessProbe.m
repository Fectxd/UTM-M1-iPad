// UTMTessProbe: does Metal's native tessellator panic the M1 GPU firmware on
// iPadOS 16?  (UTM fork)
//
// DXMT's mesh-pipeline tessellation panics the AGX firmware on M1 / iPadOS
// 16.3 (GFX DATA ABORT in agx_background).  Before porting DXMT's former
// native-tessellation pipeline back, this probe stresses the same GPU paths
// in isolation.  Settings > UTM > Tessellation Probe picks one mode; the
// probe runs a few seconds after launch (keep UTM in the foreground: iOS
// refuses GPU work from the background), resets the setting first so a
// reboot does not rerun it, and writes Documents/utm-tessprobe.log with one
// fsync per line, so after a panic the last line names the phase that ran.
//
//   1  native:        drawPatches, triangle then quad domain, factors 1..64
//   2  legacy-style:  a mesh pass with rasterization off writes the factors
//                     and control points, then drawPatches reads them (how
//                     DXMT tessellated before August 2025)
//   3  mesh control:  an object/mesh pipeline emitting many triangles (the
//                     kind of work DXMT's current tessellation produces)
//   4  object stage, 0 mesh groups: an object function (4 x 8 threads, a
//                     threadgroup barrier) writes the factors and control
//                     points, launches no mesh threadgroup, then drawPatches
//                     -- DXMT's native tessellation layout (UTM_MESH_MODE=8)
//   5  as 4 with one empty mesh threadgroup per object threadgroup

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *const kProbeKey = @"TessProbe";
static int g_log_fd = -1;

static void probe_log(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void probe_log(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"utm-tessprobe: %@", msg);
    if (g_log_fd >= 0) {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"HH:mm:ss.SSS";
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], msg];
        const char *s = line.UTF8String;
        write(g_log_fd, s, strlen(s));
        fsync(g_log_fd);
    }
}

static NSString *const kShaders = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VOut { float4 pos [[position]]; };\n"
"\n"
"[[patch(triangle)]]\n"
"vertex VOut tess_tri(uint pid [[patch_id]], float3 bc [[position_in_patch]],\n"
"                     const device float4 *cp [[buffer(0)]], constant float &t [[buffer(1)]]) {\n"
"  float4 p = cp[pid * 3 + 0] * bc.x + cp[pid * 3 + 1] * bc.y + cp[pid * 3 + 2] * bc.z;\n"
"  p.xy += 0.004 * sin(t + p.yx * 40.0);\n"
"  return VOut{p};\n"
"}\n"
"\n"
"[[patch(quad)]]\n"
"vertex VOut tess_quad(uint pid [[patch_id]], float2 uv [[position_in_patch]],\n"
"                      const device float4 *cp [[buffer(0)]], constant float &t [[buffer(1)]]) {\n"
"  float4 a = mix(cp[pid * 4 + 0], cp[pid * 4 + 1], uv.x);\n"
"  float4 b = mix(cp[pid * 4 + 2], cp[pid * 4 + 3], uv.x);\n"
"  float4 p = mix(a, b, uv.y);\n"
"  p.xy += 0.004 * sin(t + p.yx * 40.0);\n"
"  return VOut{p};\n"
"}\n"
"\n"
"fragment half4 probe_fs(VOut in [[stage_in]]) {\n"
"  return half4(half2(fract(in.pos.xy / 64.0)), 0.5h, 1.0h);\n"
"}\n"
"\n"
"/* legacy-style hull stage: a mesh threadgroup of 32 threads, one patch per\n"
"   thread, writes triangle factors (4 halves) and 3 control points; emits\n"
"   no primitives (the pipeline has rasterization off). */\n"
"using MW = metal::mesh<VOut, void, 3, 1, topology::triangle>;\n"
"[[mesh]] void hull_writer(MW m, uint tg [[threadgroup_position_in_grid]],\n"
"                          uint tid [[thread_index_in_threadgroup]],\n"
"                          device half *tf [[buffer(0)]], device float4 *cp [[buffer(1)]],\n"
"                          constant float &t [[buffer(2)]]) {\n"
"  uint p = tg * 32 + tid;\n"
"  float f = 1.0 + 63.0 * fract(sin(float(p) * 12.9898 + t) * 43758.5453);\n"
"  tf[p * 4 + 0] = half(f); tf[p * 4 + 1] = half(f); tf[p * 4 + 2] = half(f); tf[p * 4 + 3] = half(f);\n"
"  float2 c = float2(fract(float(p) * 0.618034), fract(float(p) * 0.754877)) * 2.0 - 1.0;\n"
"  float s = 0.06;\n"
"  cp[p * 3 + 0] = float4(c + float2(-s, -s), 0.5, 1.0);\n"
"  cp[p * 3 + 1] = float4(c + float2(s, -s), 0.5, 1.0);\n"
"  cp[p * 3 + 2] = float4(c + float2(0.0, s), 0.5, 1.0);\n"
"  if (tid == 0) m.set_primitive_count(0);\n"
"}\n"
"\n"
"/* object-stage hull writer: 8 patches per threadgroup, 4 threads each */\n"
"struct HPay { uint base; };\n"
"[[object]] void obj_hull_writer(object_data HPay &pay [[payload]], mesh_grid_properties g,\n"
"                                uint tg [[threadgroup_position_in_grid]],\n"
"                                uint2 tid [[thread_position_in_threadgroup]],\n"
"                                device half *tf [[buffer(0)]], device float4 *cp [[buffer(1)]],\n"
"                                constant float &t [[buffer(2)]], constant uint &groups [[buffer(3)]]) {\n"
"  threadgroup float scratch[8];\n"
"  uint p = tg * 8 + tid.y;\n"
"  if (tid.x == 0) scratch[tid.y] = 1.0 + 63.0 * fract(sin(float(p) * 12.9898 + t) * 43758.5453);\n"
"  threadgroup_barrier(mem_flags::mem_threadgroup);\n"
"  if (tid.x == 0) {\n"
"    half f = half(scratch[tid.y]);\n"
"    tf[p * 4 + 0] = f; tf[p * 4 + 1] = f; tf[p * 4 + 2] = f; tf[p * 4 + 3] = f;\n"
"  }\n"
"  if (tid.x < 3) {\n"
"    float2 c = float2(fract(float(p) * 0.618034), fract(float(p) * 0.754877)) * 2.0 - 1.0;\n"
"    float2 o = tid.x == 0 ? float2(-0.06, -0.06) : tid.x == 1 ? float2(0.06, -0.06) : float2(0.0, 0.06);\n"
"    cp[p * 3 + tid.x] = float4(c + o, 0.5, 1.0);\n"
"  }\n"
"  if (tid.x == 0 && tid.y == 0) { pay.base = tg; g.set_threadgroups_per_grid(uint3(groups, 1, 1)); }\n"
"}\n"
"using ME = metal::mesh<VOut, void, 1, 1, topology::triangle>;\n"
"[[mesh]] void empty_mesh(ME m, const object_data HPay &pay [[payload]]) {}\n"
"\n"
"/* mesh control: each object threadgroup launches 64 mesh threadgroups,\n"
"   each emitting an 8x8 vertex grid = 98 triangles. */\n"
"struct Pay { uint base; };\n"
"[[object]] void amp(object_data Pay &pay [[payload]], mesh_grid_properties g,\n"
"                    uint tg [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]]) {\n"
"  if (tid == 0) { pay.base = tg; g.set_threadgroups_per_grid(uint3(64, 1, 1)); }\n"
"}\n"
"using MM = metal::mesh<VOut, void, 64, 98, topology::triangle>;\n"
"[[mesh]] void grid_mesh(MM m, const object_data Pay &pay [[payload]],\n"
"                        uint tg [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]],\n"
"                        constant float &t [[buffer(0)]]) {\n"
"  uint id = pay.base * 64 + tg;\n"
"  float2 o = float2(fract(float(id) * 0.618034), fract(float(id) * 0.754877)) * 2.0 - 1.0;\n"
"  o += 0.01 * sin(t + float(id));\n"
"  uint x = tid % 8, y = tid / 8;\n"
"  m.set_vertex(tid, VOut{float4(o + float2(x, y) * (0.03 / 7.0), 0.5, 1.0)});\n"
"  if (tid < 49) {\n"
"    uint i = (tid / 7) * 8 + tid % 7, pi = tid * 2;\n"
"    m.set_index(pi * 3 + 0, i); m.set_index(pi * 3 + 1, i + 1); m.set_index(pi * 3 + 2, i + 8);\n"
"    m.set_index(pi * 3 + 3, i + 1); m.set_index(pi * 3 + 4, i + 9); m.set_index(pi * 3 + 5, i + 8);\n"
"  }\n"
"  if (tid == 0) m.set_primitive_count(98);\n"
"}\n";

enum { kPatches = 2048, kSecondsPerPhase = 20 };

static id<MTLRenderPipelineState> tess_pso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *vs, NSError **err) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:vs];
    d.fragmentFunction = [lib newFunctionWithName:@"probe_fs"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.maxTessellationFactor = 64;
    d.tessellationPartitionMode = MTLTessellationPartitionModeFractionalOdd;
    d.tessellationFactorFormat = MTLTessellationFactorFormatHalf;
    d.tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch;
    d.tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeNone;
    d.tessellationOutputWindingOrder = MTLWindingClockwise;
    return [dev newRenderPipelineStateWithDescriptor:d error:err];
}

static MTLRenderPassDescriptor *pass_for(id<MTLTexture> target) {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = target;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    return rp;
}

/* runs encode() into one command buffer per frame for kSecondsPerPhase,
 * logging once a second; returns NO if a command buffer failed */
static BOOL run_phase(id<MTLCommandQueue> q, NSString *name,
                      void (^encode)(id<MTLCommandBuffer> cb, float t)) {
    probe_log(@"phase %@: start", name);
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(), next = t0 + 1;
    unsigned frames = 0;
    double gpu_ms = 0;
    while (CFAbsoluteTimeGetCurrent() - t0 < kSecondsPerPhase) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = [q commandBuffer];
            encode(cb, (float)(CFAbsoluteTimeGetCurrent() - t0));
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusError) {
                probe_log(@"phase %@: command buffer error after %u frames: %@", name, frames,
                          cb.error.localizedDescription);
                return NO;
            }
            gpu_ms = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
            frames++;
        }
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now >= next) {
            probe_log(@"phase %@: %.0f s, %u frames, last frame GPU %.1f ms", name, now - t0, frames, gpu_ms);
            next = now + 1;
        }
    }
    probe_log(@"phase %@: done, %u frames", name, frames);
    return YES;
}

static NSString *run_probe(NSInteger mode) {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    probe_log(@"mode %ld on %@, iOS %@", (long)mode, dev.name, UIDevice.currentDevice.systemVersion);
    MTLCompileOptions *opts = [MTLCompileOptions new];
    if (@available(iOS 16.0, *))
        opts.languageVersion = MTLLanguageVersion3_0;
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:kShaders options:opts error:&err];
    if (!lib)
        return [NSString stringWithFormat:@"shader compile failed: %@", err.localizedDescription];

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:1024
                                                                                 height:1024
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> target = [dev newTextureWithDescriptor:td];
    id<MTLCommandQueue> q = [dev newCommandQueue];

    /* control points (4 per patch covers both domains) and factors */
    id<MTLBuffer> cp = [dev newBufferWithLength:kPatches * 4 * sizeof(float) * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> tf = [dev newBufferWithLength:kPatches * 6 * sizeof(__fp16) options:MTLResourceStorageModeShared];
    float *cpp = cp.contents;
    for (unsigned p = 0; p < kPatches; p++) {
        float cx = fmodf(p * 0.618034f, 1.0f) * 2 - 1, cy = fmodf(p * 0.754877f, 1.0f) * 2 - 1, s = 0.06f;
        float q4[4][2] = {{cx - s, cy - s}, {cx + s, cy - s}, {cx - s, cy + s}, {cx + s, cy + s}};
        for (unsigned v = 0; v < 4; v++) {
            float *o = cpp + (p * 4 + v) * 4;
            o[0] = q4[v][0]; o[1] = q4[v][1]; o[2] = 0.5f; o[3] = 1.0f;
        }
    }
    __fp16 *tfp = tf.contents;

    if (mode == 1) {
        for (int domain = 0; domain < 2; domain++) {
            BOOL quad = domain == 1;
            id<MTLRenderPipelineState> pso = tess_pso(dev, lib, quad ? @"tess_quad" : @"tess_tri", &err);
            if (!pso)
                return [NSString stringWithFormat:@"native %@ PSO failed: %@", quad ? @"quad" : @"triangle",
                                                  err.localizedDescription];
            unsigned stride = quad ? 6 : 4;
            BOOL ok = run_phase(q, quad ? @"native-quad" : @"native-triangle", ^(id<MTLCommandBuffer> cb, float t) {
                /* factors 1..64 varying per frame; the GPU of the previous frame
                 * is done (waitUntilCompleted), so rewriting in place is safe */
                for (unsigned p = 0; p < kPatches; p++) {
                    float f = 1.0f + 63.0f * (0.5f + 0.5f * sinf(t * 3.0f + p * 0.37f));
                    for (unsigned i = 0; i < stride; i++)
                        tfp[p * stride + i] = (__fp16)f;
                }
                id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(target)];
                [enc setRenderPipelineState:pso];
                [enc setVertexBuffer:cp offset:0 atIndex:0];
                [enc setVertexBytes:&t length:sizeof(t) atIndex:1];
                [enc setTessellationFactorBuffer:tf offset:0 instanceStride:0];
                for (int i = 0; i < 4; i++)
                    [enc drawPatches:0 patchStart:0 patchCount:kPatches patchIndexBuffer:nil
                        patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
                [enc endEncoding];
            });
            if (!ok)
                return @"native: command buffer error (see log)";
        }
        return @"native tessellation: 40 s, no error";
    }

    if (@available(iOS 16.0, *)) {
        if (mode == 2) {
            MTLMeshRenderPipelineDescriptor *md = [MTLMeshRenderPipelineDescriptor new];
            md.meshFunction = [lib newFunctionWithName:@"hull_writer"];
            md.rasterizationEnabled = NO;
            md.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> writer =
                [dev newRenderPipelineStateWithMeshDescriptor:md options:MTLPipelineOptionNone reflection:nil error:&err];
            if (!writer)
                return [NSString stringWithFormat:@"hull writer PSO failed: %@", err.localizedDescription];
            id<MTLRenderPipelineState> pso = tess_pso(dev, lib, @"tess_tri", &err);
            if (!pso)
                return [NSString stringWithFormat:@"native PSO failed: %@", err.localizedDescription];
            id<MTLBuffer> cpw = [dev newBufferWithLength:kPatches * 3 * sizeof(float) * 4 options:MTLResourceStorageModePrivate];
            id<MTLBuffer> tfw = [dev newBufferWithLength:kPatches * 4 * sizeof(__fp16) options:MTLResourceStorageModePrivate];
            /* mesh -> vertex ordering inside one render pass; stages are
             * MTLRenderStageMesh (16) and MTLRenderStageVertex (1).  Without
             * the method, each half gets its own encoder (ordered anyway). */
            SEL barrier_sel = @selector(memoryBarrierWithScope:afterStages:beforeStages:);
            __block BOOL logged_barrier = NO;
            BOOL ok = run_phase(q, @"legacy-style", ^(id<MTLCommandBuffer> cb, float t) {
                id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(target)];
                BOOL has_barrier = [enc respondsToSelector:barrier_sel];
                if (!logged_barrier) {
                    logged_barrier = YES;
                    probe_log(@"legacy-style: render-encoder memory barrier %@",
                              has_barrier ? @"available" : @"missing, splitting encoders");
                }
                for (int i = 0; i < 4; i++) {
                    [enc setRenderPipelineState:writer];
                    [enc setMeshBuffer:tfw offset:0 atIndex:0];
                    [enc setMeshBuffer:cpw offset:0 atIndex:1];
                    [enc setMeshBytes:&t length:sizeof(t) atIndex:2];
                    [enc drawMeshThreadgroups:MTLSizeMake(kPatches / 32, 1, 1)
                        threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1)
                          threadsPerMeshThreadgroup:MTLSizeMake(32, 1, 1)];
                    if (has_barrier) {
                        ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))objc_msgSend)(
                            enc, barrier_sel, MTLBarrierScopeBuffers, 16, 1);
                    } else {
                        [enc endEncoding];
                        MTLRenderPassDescriptor *rp = pass_for(target);
                        rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
                        enc = [cb renderCommandEncoderWithDescriptor:rp];
                    }
                    [enc setRenderPipelineState:pso];
                    [enc setVertexBuffer:cpw offset:0 atIndex:0];
                    [enc setVertexBytes:&t length:sizeof(t) atIndex:1];
                    [enc setTessellationFactorBuffer:tfw offset:0 instanceStride:0];
                    [enc drawPatches:0 patchStart:0 patchCount:kPatches patchIndexBuffer:nil
                        patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
                }
                [enc endEncoding];
            });
            return ok ? @"legacy-style (mesh writes, native draws): 20 s, no error"
                      : @"legacy-style: command buffer error (see log)";
        }
        if (mode == 4 || mode == 5) {
            uint32_t groups = mode == 5 ? 1 : 0;
            MTLMeshRenderPipelineDescriptor *md = [MTLMeshRenderPipelineDescriptor new];
            md.objectFunction = [lib newFunctionWithName:@"obj_hull_writer"];
            md.meshFunction = [lib newFunctionWithName:@"empty_mesh"];
            md.rasterizationEnabled = NO;
            md.payloadMemoryLength = 16;
            md.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> writer =
                [dev newRenderPipelineStateWithMeshDescriptor:md options:MTLPipelineOptionNone reflection:nil error:&err];
            if (!writer)
                return [NSString stringWithFormat:@"object writer PSO failed: %@", err.localizedDescription];
            id<MTLRenderPipelineState> pso = tess_pso(dev, lib, @"tess_tri", &err);
            if (!pso)
                return [NSString stringWithFormat:@"native PSO failed: %@", err.localizedDescription];
            id<MTLBuffer> cpw = [dev newBufferWithLength:kPatches * 3 * sizeof(float) * 4 options:MTLResourceStorageModePrivate];
            id<MTLBuffer> tfw = [dev newBufferWithLength:kPatches * 4 * sizeof(__fp16) options:MTLResourceStorageModePrivate];
            SEL barrier_sel = @selector(memoryBarrierWithScope:afterStages:beforeStages:);
            NSString *name = groups ? @"object-stage-1-mesh-group" : @"object-stage-0-mesh-groups";
            BOOL ok = run_phase(q, name, ^(id<MTLCommandBuffer> cb, float t) {
                id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(target)];
                BOOL has_barrier = [enc respondsToSelector:barrier_sel];
                for (int i = 0; i < 4; i++) {
                    [enc setRenderPipelineState:writer];
                    [enc setObjectBuffer:tfw offset:0 atIndex:0];
                    [enc setObjectBuffer:cpw offset:0 atIndex:1];
                    [enc setObjectBytes:&t length:sizeof(t) atIndex:2];
                    [enc setObjectBytes:&groups length:sizeof(groups) atIndex:3];
                    [enc drawMeshThreadgroups:MTLSizeMake(kPatches / 8, 1, 1)
                        threadsPerObjectThreadgroup:MTLSizeMake(4, 8, 1)
                          threadsPerMeshThreadgroup:MTLSizeMake(1, 1, 1)];
                    if (has_barrier) {
                        /* MTLRenderStageObject (8) -> MTLRenderStageVertex (1) */
                        ((void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))objc_msgSend)(
                            enc, barrier_sel, MTLBarrierScopeBuffers, 8, 1);
                    } else {
                        [enc endEncoding];
                        MTLRenderPassDescriptor *rp = pass_for(target);
                        rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
                        enc = [cb renderCommandEncoderWithDescriptor:rp];
                    }
                    [enc setRenderPipelineState:pso];
                    [enc setVertexBuffer:cpw offset:0 atIndex:0];
                    [enc setVertexBytes:&t length:sizeof(t) atIndex:1];
                    [enc setTessellationFactorBuffer:tfw offset:0 instanceStride:0];
                    [enc drawPatches:0 patchStart:0 patchCount:kPatches patchIndexBuffer:nil
                        patchIndexBufferOffset:0 instanceCount:1 baseInstance:0];
                }
                [enc endEncoding];
            });
            return ok ? [NSString stringWithFormat:@"%@: 20 s, no error", name]
                      : [NSString stringWithFormat:@"%@: command buffer error (see log)", name];
        }
        if (mode == 3) {
            MTLMeshRenderPipelineDescriptor *md = [MTLMeshRenderPipelineDescriptor new];
            md.objectFunction = [lib newFunctionWithName:@"amp"];
            md.meshFunction = [lib newFunctionWithName:@"grid_mesh"];
            md.fragmentFunction = [lib newFunctionWithName:@"probe_fs"];
            md.payloadMemoryLength = 16;
            md.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> pso =
                [dev newRenderPipelineStateWithMeshDescriptor:md options:MTLPipelineOptionNone reflection:nil error:&err];
            if (!pso)
                return [NSString stringWithFormat:@"mesh PSO failed: %@", err.localizedDescription];
            BOOL ok = run_phase(q, @"mesh-control", ^(id<MTLCommandBuffer> cb, float t) {
                id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(target)];
                [enc setRenderPipelineState:pso];
                [enc setMeshBytes:&t length:sizeof(t) atIndex:0];
                [enc drawMeshThreadgroups:MTLSizeMake(kPatches, 1, 1)
                    threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1)
                      threadsPerMeshThreadgroup:MTLSizeMake(64, 1, 1)];
                [enc endEncoding];
            });
            return ok ? @"mesh control: 20 s, no error" : @"mesh control: command buffer error (see log)";
        }
    }
    return @"unknown mode";
}

static void show_result(NSString *result) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class])
                continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows)
                if (w.isKeyWindow)
                    window = w;
        }
        UIViewController *vc = window.rootViewController;
        while (vc.presentedViewController)
            vc = vc.presentedViewController;
        if (!vc)
            return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Tessellation Probe"
                                                                       message:result
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:alert animated:YES completion:nil];
    });
}

__attribute__((constructor)) static void utm_tessprobe_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSInteger mode = [NSUserDefaults.standardUserDefaults integerForKey:kProbeKey];
        if (mode <= 0)
            return;
        /* reset first: a firmware panic reboots the iPad, and the probe must
         * not run again on the next launch */
        [NSUserDefaults.standardUserDefaults setInteger:0 forKey:kProbeKey];
        [NSUserDefaults.standardUserDefaults synchronize];
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *path = [docs stringByAppendingPathComponent:@"utm-tessprobe.log"];
        g_log_fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *result = nil;
            @autoreleasepool {
                result = run_probe(mode);
            }
            probe_log(@"result: %@", result);
            show_result(result);
        });
    });
}
