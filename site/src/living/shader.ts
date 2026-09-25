/**
 * One program draws every layer of a living painting. Each effect is an
 * inverse warp: a destination pixel asks where its paint came from, so the
 * painting keeps every brush stroke and, at rest, is exactly the original.
 * A layer has a night and a day version, cut alike; the program reads both
 * and mixes them, so the light can turn without the paint thinning out.
 */
export const vertex = /* glsl */ `#version 300 es
in vec2 a_corner;
void main() { gl_Position = vec4(a_corner, 0.0, 1.0); }`

export const fragment = /* glsl */ `#version 300 es
precision highp float;

const float TAU = 6.28318530718;

uniform sampler2D u_image;
uniform sampler2D u_field;
uniform vec4 u_rect;        // where this layer sits in the painting, in art pixels
uniform sampler2D u_dayImage;
uniform sampler2D u_dayField;
uniform vec4 u_dayRect;     // the day version is cut alike, but its layers may have other bounds
uniform float u_mix;        // 0 at night, 1 by day
uniform vec2 u_size;        // painting size in art pixels
uniform vec2 u_resolution;  // canvas size in device pixels
uniform float u_time;       // seconds into the loop
uniform float u_period;     // loop length; every motion completes whole cycles in it
uniform float u_amount;     // 0 at rest, 1 fully alive

uniform vec4 u_wind[4];     // harmonics: amplitude, cycles per loop, phase

// Rigid motion is computed on the CPU, already scaled by u_amount.
uniform mat3 u_pose;        // inverse rigid transform, destination to source
uniform vec2 u_follow;      // displacement carried by field.r (a string tied to something moving)
uniform vec4 u_swing;       // pivot.xy, angle, enabled: rotation of a hanging part about its root
uniform vec4 u_flutter;     // amplitude, wavelengths along field.r, cycles per loop, growth exponent
uniform vec2 u_flutterAxis;

uniform vec4 u_sway;        // amplitude, gust speed (px/s), flicker amplitude, flicker cycles
uniform vec2 u_swayAxis;

uniform vec4 u_swash;       // reach, cycles per loop, rise fraction, ripple amplitude
uniform vec2 u_swashAxis;
uniform float u_glint;
uniform vec3 u_light;       // strength, cycles per loop, sharpness (0 flame, 1 blinking light)
uniform vec3 u_pulse;       // center x, y, wavelength: lights pulse outward from a center instead
uniform vec3 u_wobble;      // amplitude, wavelength, cycles per loop: water in field.g sways sideways
uniform vec2 u_frames;      // frame count and current frame of a sprite strip
uniform float u_glow;       // extra lamp brightness computed on the CPU
uniform vec4 u_sheen;       // strength, sweeps per loop, band width, unused: light passing over metal in field.a
uniform vec2 u_sheenAxis;
uniform float u_opacity;

uniform vec4 u_beam;        // origin x, y, reach, spread (width gained per unit of reach)
uniform vec3 u_beamTurn;    // sideways (sin of the lamp's angle), toward the viewer (cos), glare radius

const int THREAD = 24;
uniform vec4 u_thread[THREAD]; // points along a string: x, y, half width, blur
uniform int u_threadCount;
uniform vec4 u_threadBox;      // its bounds, to skip everything else quickly
uniform vec3 u_threadColor;

uniform vec4 u_stars[4];    // x, y, radius, phase
uniform vec2 u_twinkle;     // size change, cycles per loop

out vec4 color;

float wind(float t) {
  float sum = 0.0;
  for (int i = 0; i < 4; i++) sum += u_wind[i].x * sin(TAU * u_wind[i].y * t / u_period + u_wind[i].z);
  return sum;
}

bool inside(vec2 uv) { return all(greaterThanEqual(uv, vec2(0.0))) && all(lessThanEqual(uv, vec2(1.0))); }

// field.a stores light inverted, so it is decoded here.
vec4 decode(sampler2D map, vec4 rect, vec2 q) {
  vec2 uv = (q - rect.xy) / rect.zw;
  vec4 f = texture(map, uv);
  return inside(uv) ? vec4(f.rgb, (1.0 - f.a) * 255.0 / 230.0) : vec4(0.0);
}

vec4 field(vec2 q) {
  if (u_mix <= 0.0) return decode(u_field, u_rect, q);
  if (u_mix >= 1.0) return decode(u_dayField, u_dayRect, q);
  return mix(decode(u_field, u_rect, q), decode(u_dayField, u_dayRect, q), u_mix);
}

// Sampled before the bounds are checked: mipmapped reads need their neighbours' coordinates, even outside.
vec4 paint(sampler2D map, vec4 rect, vec2 q) {
  vec2 uv = (q - rect.xy) / rect.zw;
  vec4 texel = texture(map, u_frames.x > 1.0 ? vec2((u_frames.y + uv.x) / u_frames.x, uv.y) : uv);
  return inside(uv) ? texel : vec4(0.0);
}

// Premultiplied paint mixes like light: halfway, both versions show at half strength and nothing shows through.
vec4 image(vec2 q) {
  if (u_mix <= 0.0) return paint(u_image, u_rect, q);
  if (u_mix >= 1.0) return paint(u_dayImage, u_dayRect, q);
  return mix(paint(u_image, u_rect, q), paint(u_dayImage, u_dayRect, q), u_mix);
}

vec2 rotate(vec2 p, vec2 pivot, float angle) {
  float c = cos(angle), s = sin(angle);
  vec2 d = p - pivot;
  return pivot + vec2(c * d.x - s * d.y, s * d.x + c * d.y);
}

// A smoothly varying phase, so neighbouring highlights shimmer out of step.
float scatter(vec2 p, float scale) {
  return 2.6 * sin(p.x * 0.31 * scale + 1.7 * sin(p.y * 0.23 * scale)) + 1.9 * sin(p.y * 0.37 * scale - p.x * 0.11 * scale);
}

// Waves climb the sand quickly and slip back slowly, like swash on a beach.
float swash(float t) {
  float phase = fract(u_swash.y * t / u_period);
  float rise = u_swash.z;
  return phase < rise ? smoothstep(0.0, 1.0, phase / rise) : 1.0 - smoothstep(0.0, 1.0, (phase - rise) / (1.0 - rise));
}

// A lighthouse beam is light scattered by the air: a fan along the lamp's
// direction that shortens as it turns toward or away from us, and a glare
// when it faces us. It is drawn, not painted.
vec4 beam(vec2 p, float k) {
  vec2 d = p - u_beam.xy;
  float side = u_beamTurn.x;
  float along = d.x * sign(side);
  float reach = u_beam.z * abs(side);
  float width = 1.5 + along * u_beam.w;
  float ray = along > 0.0 ? exp(-pow(d.y / width, 2.0)) * (1.0 - smoothstep(0.0, reach, along)) * smoothstep(0.0, 6.0, along) : 0.0;
  float glare = exp(-dot(d, d) / (u_beamTurn.z * u_beamTurn.z)) * pow(max(u_beamTurn.y, 0.0), 8.0);
  float light = (0.32 * ray * abs(side) + 0.8 * glare) * k;
  return vec4(vec3(1.0, 0.9, 0.72) * light, light * 0.35);
}

// A string seen in depth: thick and out of focus where it is close, fine and
// sharp far away. Each segment blends its ends' width and blur.
vec4 thread(vec2 p) {
  if (any(lessThan(p, u_threadBox.xy)) || any(greaterThan(p, u_threadBox.zw))) return vec4(0.0);
  float cover = 0.0;
  for (int i = 0; i < THREAD - 1; i++) {
    if (i + 1 >= u_threadCount) break;
    vec4 a = u_thread[i], b = u_thread[i + 1];
    vec2 ab = b.xy - a.xy;
    float h = clamp(dot(p - a.xy, ab) / dot(ab, ab), 0.0, 1.0);
    float d = length(p - a.xy - ab * h);
    float width = mix(a.z, b.z, h), blur = mix(a.w, b.w, h);
    // a line thinner than a pixel is drawn a pixel wide, and fainter
    float solid = min(1.0, width / 0.6);
    cover = max(cover, (1.0 - smoothstep(max(width, 0.6) - blur, max(width, 0.6) + blur, d)) * solid);
  }
  return vec4(u_threadColor * cover, cover);
}

void main() {
  vec2 p = vec2(gl_FragCoord.x, u_resolution.y - gl_FragCoord.y) / u_resolution * u_size;
  float t = u_time;
  float k = u_amount;

  if (u_beam.z > 0.0) {
    color = beam(p, k);
    return;
  }
  if (u_threadCount > 0) {
    color = thread(p) * u_opacity;
    return;
  }

  vec2 q = (u_pose * vec3(p, 1.0)).xy;
  q -= field(q).r * u_follow;

  if (u_swing.w > 0.0) {
    q = rotate(q, u_swing.xy, -u_swing.z);
    for (int i = 0; i < 2; i++) {
      float s = field(q).r;
      // A second, shorter wave (a whole 5/3 of the first per loop) keeps the flutter from looking mechanical.
      float wave = sin(TAU * (u_flutter.z * t / u_period - u_flutter.y * s))
        + 0.35 * sin(TAU * (floor(u_flutter.z * 5.0 / 3.0 + 0.5) * t / u_period - 1.9 * u_flutter.y * s) + 1.3);
      q -= u_flutterAxis * u_flutter.x * pow(s, u_flutter.w) * wave * k;
    }
  }

  vec4 f = field(p);
  if (u_sway.x > 0.0) {
    float gust = wind(t - p.x / u_sway.y);
    float flicker = sin(TAU * u_sway.w * t / u_period + p.x * 0.09 + p.y * 0.05) * sin(TAU * 3.0 * t / u_period + p.x * 0.031);
    q -= u_swayAxis * f.r * (u_sway.x * gust + u_sway.z * flicker) * k;
  }
  if (u_wobble.x > 0.0) {
    // Ripples bend reflections sideways, one row of water at a time.
    q.x -= f.g * u_wobble.x * sin(TAU * (p.y / u_wobble.y - u_wobble.z * t / u_period) + 0.035 * p.x) * k;
  }
  if (u_swash.x > 0.0) {
    float ripple = sin(TAU * (dot(p, u_swashAxis) / 26.0 + 16.0 * t / u_period));
    q -= u_swashAxis * f.g * (u_swash.x * swash(t) + u_swash.w * ripple) * k;
  }

  for (int i = 0; i < 4; i++) {
    vec4 star = u_stars[i];
    if (star.z <= 0.0 || distance(p, star.xy) > star.z) continue;
    float scale = 1.0 + u_twinkle.x * sin(TAU * (u_twinkle.y * t / u_period + star.w)) * k;
    q = star.xy + (p - star.xy) / scale;
  }

  color = image(q);

  if (u_glint > 0.0) {
    // Glitter shimmers in soft bands that travel toward the shore with the waves.
    float phase = scatter(p, 1.0) + dot(p, u_swashAxis) * 0.18;
    float shine = pow(0.5 + 0.5 * sin(TAU * 6.0 * t / u_period + phase), 4.0);
    color.rgb += color.a * field(q).b * (shine - 0.22) * u_glint * k * vec3(1.0, 0.93, 0.78);
    color.rgb = clamp(color.rgb, 0.0, color.a);
  }

  float sheen = 0.0;
  if (u_sheen.x > 0.0) {
    // A band of light crosses the painting during the first 40% of each sweep, then waits off canvas.
    vec2 corners = vec2(min(0.0, dot(u_size, u_sheenAxis * vec2(1.0, 0.0))) + min(0.0, u_size.y * u_sheenAxis.y),
                        max(0.0, u_size.x * u_sheenAxis.x) + max(0.0, u_size.y * u_sheenAxis.y));
    float travel = smoothstep(0.0, 0.4, fract(u_sheen.y * t / u_period));
    float center = mix(corners.x - u_sheen.z * 2.0, corners.y + u_sheen.z * 2.0, travel);
    float band = (dot(p, u_sheenAxis) - center) / u_sheen.z;
    sheen = u_sheen.x * exp(-band * band) * k;
  }

  if (u_light.x > 0.0 || u_glow != 0.0 || sheen > 0.0) {
    // A flame wavers on three whole-cycle rhythms, in step with its reflection straight below;
    // a status light blinks; a signal pulses outward from its center.
    float phase = u_pulse.z > 0.0 ? -TAU * distance(p, u_pulse.xy) / u_pulse.z : scatter(vec2(p.x, 0.0), 0.6);
    float c = u_light.y;
    float flame = 0.55 * sin(TAU * c * t / u_period + phase) + 0.3 * sin(TAU * (c * 2.0 + 3.0) * t / u_period + 2.0 * phase) + 0.15 * sin(TAU * (c * 5.0 + 1.0) * t / u_period);
    float on = smoothstep(0.2, 0.8, 0.5 + 0.5 * sin(TAU * c * t / u_period + (u_pulse.z > 0.0 ? phase : 3.0 * scatter(p, 0.6))));
    // a status light goes dark between blinks; a signal only softens between its pulses
    float blink = u_pulse.z > 0.0 ? on * 1.25 - 0.25 : on * 2.0 - 1.0;
    float glow = field(q).a * (u_light.x * mix(flame, blink, u_light.z) * k + u_glow + sheen);
    color.rgb = clamp(color.rgb * (1.0 + glow) + color.a * max(glow, 0.0) * vec3(0.18, 0.12, 0.03), 0.0, color.a);
  }

  if (u_stars[0].z > 0.0) {
    for (int i = 0; i < 4; i++) {
      vec4 star = u_stars[i];
      if (star.z <= 0.0) continue;
      float near = 1.0 - smoothstep(0.0, star.z, distance(p, star.xy));
      float pulse = sin(TAU * (u_twinkle.y * t / u_period + star.w));
      color.rgb = min(color.rgb * (1.0 + 0.35 * pulse * near * k), vec3(color.a));
    }
  }

  color *= u_opacity;
}`
