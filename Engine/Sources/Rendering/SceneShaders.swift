/// The Metal shaders the scene renderer uses.
///
/// They are kept as source text and compiled when the renderer starts. That way the
/// engine works in any app without having to bundle a shader library file, and the
/// editor and every generated game share exactly the same shaders.

enum SceneShaders {
    static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    // ---- Data shared with Swift (the layouts must match exactly) -------------------

    struct MeshVertex {
        float3 position;
        float3 normal;
        float2 uv;
        float4 color;
    };

    struct Instance {
        float4x4 model;
        float4 tint;
    };

    struct Material {
        float4 baseColor;
        float4 properties; // x roughness, y metallic, z opacity, w reserved
    };

    struct DebugVertex {
        float3 position;
        float4 color;
    };

    struct Frame {
        float4x4 viewProjection;
        float4x4 inverseViewProjection;
        float4x4 lightViewProjection;
        float4 cameraTime;       // xyz camera position, w time in seconds
        float4 sun;              // xyz direction towards the sun, w intensity
        float4 sunColorAmbient;  // rgb sun colour, w ambient strength
        float4 skyZenith;        // rgb colour, w exposure
        float4 skyHorizon;       // rgb colour, w fog density
        float4 fogColorWater;    // rgb fog colour, w water level
        float4 deepWater;        // rgb colour, w water enabled
        float4 shallowWater;     // rgb colour, w wave amplitude
        float4 terrain;          // x size, y vertices per side, z cell size, w shadow strength (0 = off)
        float4 extra;            // x water extent, y foam width, z wave scale, w wave speed
    };

    // ---- Helpers ---------------------------------------------------------------------

    static float hash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static float vnoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = hash21(i);
        float b = hash21(i + float2(1, 0));
        float c = hash21(i + float2(0, 1));
        float d = hash21(i + float2(1, 1));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    static float fbm(float2 p) {
        float value = 0.0;
        float amplitude = 0.5;
        for (int i = 0; i < 4; i++) {
            value += amplitude * vnoise(p);
            p *= 2.03;
            amplitude *= 0.5;
        }
        return value / 0.9375;
    }

    static float3 aces(float3 x) {
        return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
    }

    // Tone map and convert to display colour.
    static float3 finish(float3 colour, float exposure) {
        return pow(aces(colour * exposure), float3(1.0 / 2.2));
    }

    static float3 applyFog(float3 colour, float3 world, constant Frame& f) {
        float3 toPoint = world - f.cameraTime.xyz;
        float distance = length(toPoint);
        float amount = 1.0 - exp(-f.skyHorizon.w * distance);
        float3 dir = distance > 1e-4 ? toPoint / distance : float3(0, 0, -1);
        float sunGlow = pow(saturate(dot(dir, normalize(f.sun.xyz))), 6.0) * 0.35;
        float3 fog = mix(f.fogColorWater.rgb, f.sunColorAmbient.rgb * f.sun.w * 0.45, sunGlow);
        return mix(colour, fog, saturate(amount));
    }

    static float sampleShadow(float3 world, float3 normal, constant Frame& f,
                              depth2d<float> shadowMap, sampler shadowSampler) {
        float strength = f.terrain.w;
        if (strength <= 0.001 || f.sun.y <= 0.01) { return 1.0; }

        float3 toSun = normalize(f.sun.xyz);
        float slope = saturate(1.0 - dot(normal, toSun));
        float3 biasedWorld = world + normal * (0.08 + 0.16 * slope);
        float4 clip = f.lightViewProjection * float4(biasedWorld, 1.0);
        if (abs(clip.w) < 1e-5) { return 1.0; }
        float3 ndc = clip.xyz / clip.w;
        float2 uv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
        if (uv.x <= 0.001 || uv.x >= 0.999 || uv.y <= 0.001 || uv.y >= 0.999 || ndc.z <= 0.0 || ndc.z >= 1.0) {
            return 1.0;
        }

        float edgeFade = 1.0 - smoothstep(0.84, 0.99, max(abs(ndc.x), abs(ndc.y)));
        float2 texel = 1.0 / float2(shadowMap.get_width(), shadowMap.get_height());
        float bias = 0.0005 + 0.0012 * slope;
        float total = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                total += shadowMap.sample_compare(shadowSampler, uv + float2(x, y) * texel * 1.4, ndc.z - bias);
            }
        }
        float lit = total / 9.0;
        return mix(1.0, lit, strength * edgeFade);
    }

    static float3 lighting(float3 albedo, float3 normal, float shadow, constant Frame& f) {
        float3 toSun = normalize(f.sun.xyz);
        float facing = saturate(dot(normal, toSun));
        float3 sun = f.sunColorAmbient.rgb * f.sun.w * facing * shadow;

        // Sky hemisphere + warm ground bounce + subtle sun wrap on shadowed sides.
        float up = 0.5 + 0.5 * normal.y;
        float3 skyAmbient = mix(f.skyHorizon.rgb * 0.45, f.skyZenith.rgb * 0.95 + 0.08, up);
        float3 groundBounce = mix(f.skyHorizon.rgb * 0.25, float3(0.20, 0.17, 0.14), 0.55) * saturate(-normal.y * 0.6 + 0.25);
        float sunWrap = pow(saturate(dot(-normal, toSun)), 2.0) * 0.06;
        float3 ambient = (skyAmbient + groundBounce) * f.sunColorAmbient.w
                       + f.sunColorAmbient.rgb * f.sun.w * sunWrap * f.sunColorAmbient.w;
        return albedo * (sun + ambient);
    }

    // ---- Shadow Pass ------------------------------------------------------------------

    struct ShadowOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex ShadowOut vs_shadow(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant MeshVertex* vertices [[buffer(0)]],
                               constant Frame& frame [[buffer(1)]],
                               constant Instance* instances [[buffer(2)]]) {
        MeshVertex v = vertices[vid];
        Instance inst = instances[iid];
        float4 world = inst.model * float4(v.position, 1.0);
        ShadowOut out;
        out.position = frame.lightViewProjection * world;
        out.uv = v.uv;
        return out;
    }

    fragment void fs_shadow_cutout(ShadowOut in [[stage_in]],
                                   constant Material& material [[buffer(1)]],
                                   texture2d<float> baseColorTexture [[texture(0)]],
                                   sampler textureSampler [[sampler(0)]]) {
        float alpha = baseColorTexture.sample(textureSampler, in.uv).a * material.baseColor.a;
        if (alpha < 0.45) { discard_fragment(); }
    }

    // ---- Meshes (terrain, roads, props) -----------------------------------------------

    struct MeshOut {
        float4 position [[position]];
        float3 world;
        float3 normal;
        float2 uv;
        float4 color;
    };

    vertex MeshOut vs_mesh(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant MeshVertex* vertices [[buffer(0)]],
                           constant Frame& frame [[buffer(1)]],
                           constant Instance* instances [[buffer(2)]]) {
        MeshVertex v = vertices[vid];
        Instance inst = instances[iid];
        float4 world = inst.model * float4(v.position, 1.0);
        MeshOut out;
        out.position = frame.viewProjection * world;
        out.world = world.xyz;
        out.normal = normalize((inst.model * float4(v.normal, 0.0)).xyz);
        out.uv = v.uv;
        out.color = v.color * inst.tint;
        return out;
    }

    fragment float4 fs_prop(MeshOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                            depth2d<float> shadowMap [[texture(2)]],
                            sampler shadowSampler [[sampler(1)]]) {
        float3 normal = normalize(in.normal);
        float shadow = sampleShadow(in.world, normal, f, shadowMap, shadowSampler);
        float3 colour = lighting(in.color.rgb, normal, shadow, f);
        float3 viewDir = normalize(f.cameraTime.xyz - in.world);
        float3 halfVec = normalize(viewDir + normalize(f.sun.xyz));
        float spec = pow(saturate(dot(normal, halfVec)), 36.0) * 0.10 * shadow;
        colour += f.sunColorAmbient.rgb * f.sun.w * spec;
        colour = applyFog(colour, in.world, f);
        return float4(finish(colour, f.skyZenith.w), 1.0);
    }

    fragment float4 fs_terrain(MeshOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                               depth2d<float> shadowMap [[texture(2)]],
                               sampler shadowSampler [[sampler(1)]]) {
        float4 w = in.color;   // paint weights: grass, rock, sand, dirt
        float2 p = in.world.xz;
        float broad = fbm(p * 0.05);
        float fine = fbm(p * 0.9);
        float speckle = vnoise(p * 6.0);

        float3 grass = float3(0.16, 0.30, 0.09) * (0.75 + 0.5 * broad) * (0.9 + 0.2 * fine);
        float3 rock  = float3(0.36, 0.34, 0.31) * (0.7 + 0.6 * fine) * (0.92 + 0.16 * speckle);
        float3 sand  = float3(0.74, 0.65, 0.45) * (0.88 + 0.24 * fine);
        float3 dirt  = float3(0.34, 0.24, 0.15) * (0.75 + 0.5 * broad) * (0.92 + 0.16 * speckle);

        float3 albedo = grass * w.x + rock * w.y + sand * w.z + dirt * w.w;
        float3 normal = normalize(in.normal);
        float shadow = sampleShadow(in.world, normal, f, shadowMap, shadowSampler);
        float3 colour = lighting(albedo, normal, shadow, f);
        colour = applyFog(colour, in.world, f);
        return float4(finish(colour, f.skyZenith.w), 1.0);
    }

    fragment float4 fs_road(MeshOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                            depth2d<float> shadowMap [[texture(2)]],
                            sampler shadowSampler [[sampler(1)]]) {
        float across = in.uv.x;
        float along = in.uv.y;
        float3 normal = normalize(in.normal);
        float shadow = sampleShadow(in.world, normal, f, shadowMap, shadowSampler);
        float3 viewDir = normalize(f.cameraTime.xyz - in.world);
        float3 halfVec = normalize(viewDir + normalize(f.sun.xyz));

        if (in.color.a < 0.5) {
            // Mountain gravel / dirt rally road with dual compacted tire ruts and crushed-stone grain.
            float broad = fbm(in.world.xz * 0.14);
            float pebble = vnoise(in.world.xz * 7.5);
            float fineGrit = vnoise(in.world.xz * 22.0);
            float3 gravelBase = in.color.rgb * (0.72 + 0.42 * broad) * (0.86 + 0.28 * pebble);
            float3 crushedStone = mix(gravelBase, float3(0.42, 0.39, 0.35), fineGrit * 0.35);

            float rutL = exp(-pow((across - 0.30) / 0.11, 2.0));
            float rutR = exp(-pow((across - 0.70) / 0.11, 2.0));
            float rutFactor = saturate(rutL + rutR);
            float3 rutColor = crushedStone * 0.76;
            float edgeStones = smoothstep(0.36, 0.50, abs(across - 0.5));
            float3 vergeRock = mix(crushedStone, float3(0.33, 0.30, 0.25), edgeStones * 0.55);
            float3 albedo = mix(vergeRock, rutColor, rutFactor * 0.65);

            float3 colour = lighting(albedo, normal, shadow, f);
            float gritSpec = pow(saturate(dot(normal, halfVec)), 18.0) * (0.02 + 0.05 * fineGrit) * shadow;
            colour += f.sunColorAmbient.rgb * f.sun.w * gritSpec;
            colour = applyFog(colour, in.world, f);
            return float4(finish(colour, f.skyZenith.w), 1.0);
        }

        float grain = 0.75 + 0.5 * vnoise(in.world.xz * 5.0) * (0.6 + 0.4 * vnoise(in.world.xz * 0.7));
        float3 tarmac = float3(0.075, 0.077, 0.082) * grain;

        float edgeLine = step(across, 0.04) + step(0.96, across);
        float dash = step(abs(across - 0.5), 0.008) * step(fract(along / 9.0), 0.5);
        float3 paint = float3(0.8, 0.8, 0.76);
        float3 albedo = mix(tarmac, paint, saturate(edgeLine + dash));

        float3 colour = lighting(albedo, normal, shadow, f);
        float asphaltSpec = pow(saturate(dot(normal, halfVec)), 28.0) * (0.06 + 0.06 * grain) * shadow;
        colour += f.sunColorAmbient.rgb * f.sun.w * asphaltSpec;
        colour = applyFog(colour, in.world, f);
        return float4(finish(colour, f.skyZenith.w), 1.0);
    }

    static float4 shadeTextured(MeshOut in, constant Frame& f, constant Material& material,
                                texture2d<float> baseColorTexture, texture2d<float> normalTexture,
                                sampler textureSampler, depth2d<float> shadowMap, sampler shadowSampler,
                                bool frontFacing, bool alphaCutout) {
        float4 sampled = baseColorTexture.sample(textureSampler, in.uv);
        float alpha = saturate(sampled.a * material.baseColor.a * in.color.a);
        if (alphaCutout && alpha < 0.45) { discard_fragment(); }

        float3 normal = normalize(in.normal);
        if (!frontFacing) { normal = -normal; }

        if (material.properties.w > 0.5) {
            // Build a tangent frame from the interpolated world position and UVs only when a normal map is bound.
            float3 dpdx = dfdx(in.world);
            float3 dpdy = dfdy(in.world);
            float2 duvdx = dfdx(in.uv);
            float2 duvdy = dfdy(in.uv);
            float determinant = duvdx.x * duvdy.y - duvdx.y * duvdy.x;
            if (abs(determinant) > 1e-5) {
                float3 tangent = normalize((dpdx * duvdy.y - dpdy * duvdx.y) / determinant);
                tangent = normalize(tangent - normal * dot(normal, tangent));
                float3 bitangent = normalize(cross(normal, tangent));
                float3 mapNormal = normalTexture.sample(textureSampler, in.uv).xyz * 2.0 - 1.0;
                normal = normalize(tangent * mapNormal.x + bitangent * mapNormal.y + normal * mapNormal.z);
            }
        }

        float shadow = sampleShadow(in.world, normal, f, shadowMap, shadowSampler);
        float3 albedo = sampled.rgb * material.baseColor.rgb * in.color.rgb;
        float3 colour = lighting(albedo, normal, shadow, f);

        float3 viewDirection = normalize(f.cameraTime.xyz - in.world);
        float3 sunDir = normalize(f.sun.xyz);
        float3 halfVector = normalize(viewDirection + sunDir);
        float roughness = clamp(material.properties.x, 0.04, 1.0);
        float metallic = saturate(material.properties.y);

        float NdotV = saturate(dot(normal, viewDirection));
        float3 f0 = mix(float3(0.04), albedo, metallic);
        float3 fresnel = f0 + (1.0 - f0) * pow(1.0 - NdotV, 5.0);

        float specularPower = mix(192.0, 8.0, roughness);
        float specular = pow(saturate(dot(normal, halfVector)), specularPower) * shadow;
        colour += f.sunColorAmbient.rgb * f.sun.w * specular * fresnel * (1.2 - roughness * 0.7);

        // Sky environment reflection (strongest on metallic paint and translucent glass).
        float3 reflected = reflect(-viewDirection, normal);
        float3 envSky = mix(f.skyHorizon.rgb, f.skyZenith.rgb, pow(saturate(reflected.y), 0.5));
        float envStrength = (1.0 - roughness * 0.85) * (0.25 + 0.75 * metallic + (alpha < 0.98 ? 0.55 : 0.0));
        colour += envSky * fresnel * envStrength * f.sunColorAmbient.w;

        colour = applyFog(colour, in.world, f);
        return float4(finish(colour, f.skyZenith.w), alphaCutout ? 1.0 : alpha);
    }

    fragment float4 fs_textured(MeshOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                                constant Material& material [[buffer(1)]],
                                texture2d<float> baseColorTexture [[texture(0)]],
                                texture2d<float> normalTexture [[texture(1)]],
                                depth2d<float> shadowMap [[texture(2)]],
                                sampler textureSampler [[sampler(0)]],
                                sampler shadowSampler [[sampler(1)]],
                                bool frontFacing [[front_facing]]) {
        return shadeTextured(in, f, material, baseColorTexture, normalTexture,
                             textureSampler, shadowMap, shadowSampler, frontFacing, false);
    }

    fragment float4 fs_textured_cutout(MeshOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                                       constant Material& material [[buffer(1)]],
                                       texture2d<float> baseColorTexture [[texture(0)]],
                                       texture2d<float> normalTexture [[texture(1)]],
                                       depth2d<float> shadowMap [[texture(2)]],
                                       sampler textureSampler [[sampler(0)]],
                                       sampler shadowSampler [[sampler(1)]],
                                       bool frontFacing [[front_facing]]) {
        return shadeTextured(in, f, material, baseColorTexture, normalTexture,
                             textureSampler, shadowMap, shadowSampler, frontFacing, true);
    }

    // ---- Sky -------------------------------------------------------------------------

    struct SkyOut {
        float4 position [[position]];
        float2 ndc;
    };

    vertex SkyOut vs_sky(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        SkyOut out;
        out.ndc = p * 2.0 - 1.0;
        out.position = float4(out.ndc, 1.0, 1.0);
        return out;
    }

    fragment float4 fs_sky(SkyOut in [[stage_in]], constant Frame& f [[buffer(0)]]) {
        float4 nearPoint = f.inverseViewProjection * float4(in.ndc, 0.0, 1.0);
        float4 farPoint = f.inverseViewProjection * float4(in.ndc, 1.0, 1.0);
        float3 dir = normalize(farPoint.xyz / farPoint.w - nearPoint.xyz / nearPoint.w);
        float3 toSun = normalize(f.sun.xyz);

        float height = dir.y;
        float3 sky = mix(f.skyHorizon.rgb, f.skyZenith.rgb, pow(saturate(height), 0.45));
        sky = mix(sky, f.fogColorWater.rgb, saturate(-height * 5.0));

        float s = saturate(dot(dir, toSun));
        float glow = pow(s, 6.0) * 0.30 + pow(s, 64.0) * 0.55;
        float disc = smoothstep(0.9994, 0.9998, s);
        float3 sunColour = f.sunColorAmbient.rgb * f.sun.w;
        float3 colour = sky + sunColour * (glow * 0.35 + disc * 4.0);
        return float4(finish(colour, f.skyZenith.w), 1.0);
    }

    // ---- Water -----------------------------------------------------------------------

    struct WaterOut {
        float4 position [[position]];
        float3 world;
    };

    vertex WaterOut vs_water(uint vid [[vertex_id]], constant Frame& f [[buffer(1)]]) {
        const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(1, 1),
                                    float2(-1, -1), float2(1, 1), float2(-1, 1) };
        float2 xz = f.cameraTime.xz + corners[vid] * f.extra.x;
        float3 world = float3(xz.x, f.fogColorWater.w, xz.y);
        WaterOut out;
        out.world = world;
        out.position = f.viewProjection * float4(world, 1.0);
        return out;
    }

    static float terrainHeightAt(float2 xz, constant Frame& f, texture2d<float, access::read> tex) {
        float res = f.terrain.y;
        if (res < 2.0) { return -1000.0; }
        float2 g = clamp((xz + f.terrain.x * 0.5) / f.terrain.z, 0.0, res - 1.0);
        uint2 i0 = uint2(floor(min(g, float2(res - 1.001))));
        float2 fr = g - float2(i0);
        float h00 = tex.read(i0).r;
        float h10 = tex.read(i0 + uint2(1, 0)).r;
        float h01 = tex.read(i0 + uint2(0, 1)).r;
        float h11 = tex.read(i0 + uint2(1, 1)).r;
        return mix(mix(h00, h10, fr.x), mix(h01, h11, fr.x), fr.y);
    }

    static float3 waveNormal(float2 p, float t, constant Frame& f) {
        const float2 dirs[4] = { float2(0.9578, 0.2873), float2(-0.5145, 0.8575),
                                 float2(0.1961, -0.9806), float2(-0.8944, -0.4472) };
        const float k[4] = { 0.35, 0.6, 1.3, 2.6 };
        const float a[4] = { 0.18, 0.10, 0.05, 0.025 };
        const float w[4] = { 0.9, 1.2, 1.8, 2.7 };
        float2 slope = float2(0.0);
        float scale = max(f.extra.z, 0.01);
        float amplitude = max(f.shallowWater.w, 0.0);
        for (int i = 0; i < 4; i++) {
            float phase = dot(dirs[i], p * scale) * k[i] + w[i] * t * f.extra.w;
            slope += dirs[i] * (k[i] * a[i] * amplitude * cos(phase));
        }
        return normalize(float3(-slope.x, 1.0, -slope.y));
    }

    fragment float4 fs_water(WaterOut in [[stage_in]], constant Frame& f [[buffer(0)]],
                             texture2d<float, access::read> heightTexture [[texture(0)]]) {
        float level = f.fogColorWater.w;
        float depth = level - terrainHeightAt(in.world.xz, f, heightTexture);
        if (depth < -0.05) { discard_fragment(); }
        depth = max(depth, 0.0);
        float time = f.cameraTime.w;

        float3 view = normalize(f.cameraTime.xyz - in.world);
        float3 normal = waveNormal(in.world.xz, time, f);
        normal = normalize(mix(float3(0.0, 1.0, 0.0), normal, saturate(0.35 + depth * 0.25)));

        float depthMix = saturate(depth / 14.0);
        float3 toSun = normalize(f.sun.xyz);
        float3 body = mix(f.shallowWater.rgb, f.deepWater.rgb, pow(depthMix, 0.55));
        body *= f.sunColorAmbient.w * 0.7 + 0.5 * saturate(toSun.y);

        float fresnel = 0.03 + 0.97 * pow(1.0 - saturate(dot(normal, view)), 5.0);
        float3 reflected = reflect(-view, normal);
        float3 sky = mix(f.skyHorizon.rgb, f.skyZenith.rgb, pow(saturate(reflected.y), 0.5));
        float3 sunColour = f.sunColorAmbient.rgb * f.sun.w;
        float glint = pow(saturate(dot(reflected, toSun)), 400.0);

        float3 colour = mix(body, sky, fresnel) + sunColour * glint * 2.5;

        float shore = 1.0 - smoothstep(0.0, max(f.extra.y, 0.05), depth);
        float ripple = fbm(in.world.xz * 0.5 + time * 0.12) + 0.25 * sin(depth * 4.5 - time * 1.4);
        float foam = shore * smoothstep(0.45, 0.8, ripple);
        colour = mix(colour, float3(1.0), foam * 0.85);

        colour = applyFog(colour, in.world, f);
        float alpha = max(mix(0.30, 0.97, smoothstep(0.0, 2.5, depth)), foam);
        return float4(finish(colour, f.skyZenith.w), alpha);
    }

    // ---- Debug shapes -----------------------------------------------------------------

    struct DebugOut {
        float4 position [[position]];
        float4 color;
    };

    vertex DebugOut vs_debug(uint vid [[vertex_id]],
                             constant DebugVertex* vertices [[buffer(0)]],
                             constant Frame& f [[buffer(1)]]) {
        DebugVertex v = vertices[vid];
        DebugOut out;
        out.position = f.viewProjection * float4(v.position, 1.0);
        out.color = v.color;
        return out;
    }

    fragment float4 fs_debug(DebugOut in [[stage_in]]) {
        return in.color;
    }
    """#
}
