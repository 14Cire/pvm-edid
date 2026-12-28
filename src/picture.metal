// Draws the desktop onto the PVM's signal: stretch, position, geometry, convergence, scanlines.
// Compiled when the app starts, so it can be edited in Non.app/Contents/Resources.
#include <metal_stdlib>
using namespace metal;

struct Uniforms {          // same layout as in picture.h
    float2 signal;         // size of the signal, in pixels
    float2 desk;           // size of the desktop, in pixels
    float2 extent;         // half-size of the picture; the raster spans -1…1 both ways
    float2 centre;
    float2 black;          // pixels kept black at the left and right end of each line
    float top, bottom;     // width lost at the very top and bottom
    float trapezoid, pin;
    float angle, bow;
    float firstLine;       // scanline look: output line on which the picture starts
    float rows;            //                number of picture rows
    float perRow;          //                output lines per row, 0 = look off
    float lit;             //                light left in the last line of each row
    float converge;        // 0: no convergence correction
    float outside;         // blue light around the picture, 0 = black
    float2 offset[18];     // red 3×3, then blue 3×3: how far to move the colour, in output pixels
};

struct Vertex { float4 position [[position]]; };

vertex Vertex cover(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return {float4(p * 2 - 1, 0, 1)};
}

typedef texture2d<float, access::read> Desk;

// Mean colour of the desktop between two corners given in desktop pixels.
// Averaging whole areas keeps 1:1 and whole-number stretches exact and shrinks without gaps.
static float3 area(float2 a, float2 b, constant Uniforms &u, Desk t) {
    int2 lo = int2(floor(a)), hi = min(int2(ceil(b)), lo + 9);
    float3 sum = 0;
    float inside = 0, all = (b.x - a.x) * (b.y - a.y);
    for (int y = max(lo.y, 0); y < min(hi.y, int(u.desk.y)); y++) {
        float wy = min(b.y, y + 1.0f) - max(a.y, float(y));
        for (int x = max(lo.x, 0); x < min(hi.x, int(u.desk.x)); x++) {
            float w = wy * (min(b.x, x + 1.0f) - max(a.x, float(x)));
            sum += t.read(uint2(x, y)).rgb * w;
            inside += w;
        }
    }
    sum.b += u.outside * (all - inside);
    return sum / all;
}

// 0 in the inner half of the height, rising to 1 at the edge.
static float edge(float b) { float q = saturate(b * 2 - 1); return q * q; }

// Output pixel column x at picture height b (-1 top, 1 bottom), covering desktop rows y0…y1.
static float3 span(float x, float b, float y0, float y1, constant Uniforms &u, Desk t) {
    float width = u.extent.x * (1 + u.trapezoid * b + u.pin * (1 - b * b)
                                - u.top * edge(-b) - u.bottom * edge(b));
    float centre = u.centre.x + u.angle * b + u.bow * (1 - b * b);
    float step = u.desk.x / (width * u.signal.x);
    float mid = ((x / u.signal.x * 2 - 1 - centre) / width * 0.5f + 0.5f) * u.desk.x;
    return area(float2(mid - step / 2, y0), float2(mid + step / 2, y1), u, t);
}

// One output line of the scanline look, s lines below the top of the picture.
static float3 scanline(float x, float s, constant Uniforms &u, Desk t) {
    float row = floor(s / u.perRow);
    if (row < 0 || row >= u.rows) return float3(0, 0, u.outside);
    float light = s - row * u.perRow >= u.perRow - 1 ? u.lit : 1;
    float h = u.desk.y / u.rows;
    return light * span(x, (row + 0.5f) / u.rows * 2 - 1, row * h, (row + 1) * h, u, t);
}

static float3 colour(float2 p, constant Uniforms &u, Desk t) {
    if (u.perRow > 0) {
        float s = p.y - 0.5f - u.firstLine, whole = floor(s), part = s - whole;
        float3 c = scanline(p.x, whole, u, t);
        return part > 0.001f ? mix(c, scanline(p.x, whole + 1, u, t), part) : c;
    }
    float b = (p.y / u.signal.y * 2 - 1 - u.centre.y) / u.extent.y;
    float step = u.desk.y / (u.extent.y * u.signal.y);
    float mid = (b * 0.5f + 0.5f) * u.desk.y;
    return span(p.x, b, mid - step / 2, mid + step / 2, u, t);
}

// Convergence offset at output position p, interpolated between the 3×3 points.
static float2 offsetAt(int first, float2 p, constant Uniforms &u) {
    float2 g = saturate(p / u.signal) * 2, cell = min(floor(g), 1.0f), f = g - cell;
    int k = first + int(cell.y) * 3 + int(cell.x);
    return mix(mix(u.offset[k], u.offset[k + 1], f.x), mix(u.offset[k + 3], u.offset[k + 4], f.x), f.y);
}

fragment float4 picture(Vertex in [[stage_in]], constant Uniforms &u [[buffer(0)]], Desk t [[texture(0)]]) {
    float2 p = in.position.xy;
    if (p.x < u.black.x || p.x > u.signal.x - u.black.y) return float4(0, 0, 0, 1);
    float3 c = colour(p, u, t);
    if (u.converge > 0) {
        c.r = colour(p - offsetAt(0, p, u), u, t).r;
        c.b = colour(p - offsetAt(9, p, u), u, t).b;
    }
    return float4(c, 1);
}
