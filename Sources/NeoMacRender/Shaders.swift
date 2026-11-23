/// The Metal shaders, compiled when a renderer is created.
///
/// The source is a Swift string rather than a `.metal` file so that it builds the same way
/// under `swift build`, `swift test` and Xcode, none of which then needs a resource bundle.
///
/// One pipeline draws every quad. Each instance says what it is:
/// - 0: a solid rectangle (cell backgrounds, straight underlines, strikethrough)
/// - 1: a glyph sampled from a one-channel coverage page, tinted with the instance colour
/// - 2: a colour glyph sampled from a BGRA page
/// - 3: an undercurl, a sine wave computed per pixel
/// - 4: a dotted line
/// - 5: a dashed line
///
/// The line patterns are phased by the distance from the grid's left edge, so the pattern
/// runs unbroken through adjacent cells and moves with its grid.
///
/// Colours are premultiplied and blended as stored, with no conversion to linear light:
/// the target is `bgra8Unorm`, so glyph coverage blends in gamma space, which matches the
/// weight of text drawn by Core Graphics (plan decision A7, SPEC.md REND-4).
enum Shaders {
  static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Instance {
      float2 origin;    // top-left corner, in pixels from the grid's origin
      float2 size;      // in pixels
      float2 uvOrigin;  // glyphs: top-left texel in the atlas page; lines: x is the period
      float2 uvSize;    // glyphs: size in texels
      float4 color;     // sRGB, not premultiplied
      uint kind;
      float thickness;  // lines: stroke thickness in pixels
    };

    struct Uniforms {
      float2 viewport;  // target size in pixels
      float2 offset;    // the grid's origin in pixels
      float2 atlasSize; // size of an atlas page in texels
    };

    struct Fragment {
      float4 position [[position]];
      float2 uv;
      float2 local;     // pixels from the quad's top-left corner
      float gridX;      // pixels from the grid's left edge
      float2 size [[flat]];
      float4 color [[flat]];
      uint kind [[flat]];
      float thickness [[flat]];
      float period [[flat]];
    };

    vertex Fragment vertexMain(uint vertexID [[vertex_id]],
                               uint instanceID [[instance_id]],
                               const device Instance *instances [[buffer(0)]],
                               constant Uniforms &uniforms [[buffer(1)]]) {
      Instance instance = instances[instanceID];
      float2 corner = float2(vertexID & 1, (vertexID >> 1) & 1);
      float2 pixel = uniforms.offset + instance.origin + corner * instance.size;
      Fragment out;
      out.position = float4(pixel.x / uniforms.viewport.x * 2.0 - 1.0,
                            1.0 - pixel.y / uniforms.viewport.y * 2.0, 0.0, 1.0);
      out.uv = (instance.uvOrigin + corner * instance.uvSize) / uniforms.atlasSize;
      out.local = corner * instance.size;
      out.gridX = instance.origin.x + corner.x * instance.size.x;
      out.size = instance.size;
      out.color = instance.color;
      out.kind = instance.kind;
      out.thickness = instance.thickness;
      out.period = instance.uvOrigin.x;
      return out;
    }

    fragment float4 fragmentMain(Fragment in [[stage_in]],
                                 texture2d<float> atlas [[texture(0)]],
                                 sampler atlasSampler [[sampler(0)]]) {
      float alpha = 1.0;
      switch (in.kind) {
        case 1:
          alpha = atlas.sample(atlasSampler, in.uv).r;
          break;
        case 2:
          return atlas.sample(atlasSampler, in.uv);
        case 3: {
          // A sine wave down the middle of the quad, one cycle per period.
          float amplitude = (in.size.y - in.thickness) * 0.5;
          float center = in.size.y * 0.5
              + sin(in.gridX * 6.2831853 / in.period) * amplitude;
          alpha = clamp(in.thickness * 0.5 + 0.5 - abs(in.local.y - center), 0.0, 1.0);
          break;
        }
        case 4:
          alpha = fmod(floor(in.gridX), in.period) < in.period * 0.5 ? 1.0 : 0.0;
          break;
        case 5:
          alpha = fmod(floor(in.gridX), in.period) < in.period * 0.6 ? 1.0 : 0.0;
          break;
        default:
          break;
      }
      alpha *= in.color.a;
      return float4(in.color.rgb * alpha, alpha);
    }
    """
}
