/// Compiled at run time: SwiftPM's command line does not build .metal files.
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct PanelUniforms {
        float4x4 mvp;
        float2 size;        // metres
        float bendRadius;   // 0 when flat
        float highlight;    // 0...1
        float corner;       // metres
        float ring;         // metres, width of the highlight frame
        uint segments;
        float opacity;
    };

    struct PanelOut {
        float4 position [[position]];
        float2 p;           // metres on the surface, from its centre
    };

    vertex PanelOut panelVertex(uint vid [[vertex_id]], constant PanelUniforms &u [[buffer(0)]]) {
        float2 half_ = u.size * 0.5 + u.ring * 3.0;
        float2 p = float2(mix(-half_.x, half_.x, float(vid / 2) / float(u.segments)),
                          (vid & 1) ? half_.y : -half_.y);
        float3 local = float3(p, 0);
        if (u.bendRadius > 0) {
            float a = p.x / u.bendRadius;
            local.x = u.bendRadius * sin(a);
            local.z = u.bendRadius * (1 - cos(a));
        }
        PanelOut o;
        o.position = u.mvp * float4(local, 1);
        o.p = p;
        return o;
    }

    fragment float4 panelFragment(PanelOut in [[stage_in]],
                                  constant PanelUniforms &u [[buffer(0)]],
                                  texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
        float2 uv = float2(in.p.x / u.size.x + 0.5, 0.5 - in.p.y / u.size.y);
        float2 dx = dfdx(uv), dy = dfdy(uv);
        float2 texSize = float2(tex.get_width(), tex.get_height());
        float rho = max(length(dx * texSize), length(dy * texSize));
        // Captured pixels per display pixel. At 1:1 or magnified: one plain sample. When shrinking:
        // four rotated-grid samples from a sharper mip, which keeps small text crisper than trilinear alone.
        float k = saturate(rho - 1);
        gradient2d g(dx * (1 - 0.5 * k), dy * (1 - 0.5 * k));
        float3 c;
        if (k <= 0) {
            c = tex.sample(s, uv, g).rgb;
        } else {
            float2 a = (0.125 * dx + 0.375 * dy) * k, b = (0.375 * dx - 0.125 * dy) * k;
            c = 0.25 * (tex.sample(s, uv + a, g).rgb + tex.sample(s, uv - a, g).rgb
                      + tex.sample(s, uv + b, g).rgb + tex.sample(s, uv - b, g).rgb);
        }

        float2 q = abs(in.p) - u.size * 0.5 + u.corner;
        float d = length(max(q, 0)) + min(max(q.x, q.y), 0.0) - u.corner;
        float aa = max(fwidth(d), 1e-6);
        float inside = saturate(0.5 - d / aa);
        float ring = saturate(0.5 - (d - u.ring * 2) / aa) - saturate(0.5 - (d - u.ring) / aa);
        ring = saturate(ring) * u.highlight;
        float3 ringColor = float3(0.13, 0.45, 1.0);
        return float4(c * inside + ringColor * ring, inside + ring) * u.opacity;
    }

    struct EnvUniforms {
        float4x4 headToWorld;   // rotation only
        float4 eye;             // world position, metres
        float2 tangent;         // half extents of the view at 1 m
        float gradient, stars, grid;
        float floorY;
    };

    struct EnvOut { float4 position [[position]]; float2 ndc; };

    vertex EnvOut envVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2) * 2 - 1;
        EnvOut o; o.position = float4(p, 1, 1); o.ndc = p; return o;
    }

    static float3 hash3(float3 p) {
        p = fract(p * float3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return fract((p.xxy + p.yxx) * p.zyx);
    }

    fragment float4 envFragment(EnvOut in [[stage_in]], constant EnvUniforms &u [[buffer(0)]]) {
        float3 dir = normalize((u.headToWorld * float4(in.ndc * u.tangent, -1, 0)).xyz);
        float3 c = 0;
        if (u.gradient > 0) {
            // Barely there: anything brighter is a grey veil on see-through optics.
            float h = exp(-abs(dir.y + 0.15) * 3.0);
            c += float3(0.0022, 0.0040, 0.0105) * h * u.gradient;
        }
        if (u.stars > 0) {
            float3 a = abs(dir);
            float face; float2 f;
            if (a.x > a.y && a.x > a.z) { face = dir.x > 0 ? 1 : 2; f = dir.yz / a.x; }
            else if (a.y > a.z) { face = dir.y > 0 ? 3 : 4; f = dir.xz / a.y; }
            else { face = dir.z > 0 ? 5 : 6; f = dir.xy / a.z; }
            float2 cellPos = (f + 1) * 24;
            float2 cell = floor(cellPos);
            float3 r = hash3(float3(cell, face * 17));
            if (r.z > 0.72) {
                // Wider than a pixel, so stars glide instead of twinkling as the head moves.
                float2 off = (cellPos - cell - (0.15 + 0.7 * r.xy)) / 24;
                float bright = 0.05 + 0.5 * pow((r.z - 0.72) / 0.28, 4.0);
                c += float3(0.75, 0.85, 1.0) * bright * exp(-dot(off, off) / (0.0007 * 0.0007)) * u.stars;
            }
        }
        float2 ground = 0; float reach = 0;
        if (dir.y < -0.02) {
            float t = (u.floorY - u.eye.y) / dir.y;
            ground = u.eye.xz + dir.xz * t;
            reach = t > 0 ? exp(-t * 0.22) : 0;
        }
        float2 w = fwidth(ground);
        if (u.grid > 0 && reach > 0) {
            float2 lw = max(w * 1.2, 0.006);
            float2 dist = abs(fract(ground - 0.5) - 0.5);
            float2 line = saturate(1 - dist / lw) * saturate(1.5 - w * 3);
            c += float3(0.02, 0.07, 0.14) * max(line.x, line.y) * reach * u.grid;
        }
        // Half a step of noise hides banding in the dark gradient.
        float n = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
        c = max(c + (n - 0.5) * 0.0003 * step(1e-5, c), 0.0);
        return float4(c, 1);
    }
    """
}
