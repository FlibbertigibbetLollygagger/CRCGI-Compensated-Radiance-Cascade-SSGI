"""The two camera fits in the pixel-shader build, split over small passes.

PS_CamMotion adds up 58 sums over 144 grid points, twice, in one pixel. The Direct3D 11 compiler needs minutes for that loop. The compute
build runs it as a thread group (port.py, CAMMOTION_KERNEL); here two passes of 15 x 1 pixels hold the sums, four per pixel, and
PS_CamMotion only solves them. Same equations; the sums are no longer repeated in each of its four pixels. PS_CamPose is the same case
with 28 sums and four rounds: one pass of 7 x 1 pixels per round, each solving the sums of the round before.
"""
import re

RESOURCES = '''
// The sums of the camera motion's fit, 15 x 1: four of the 45 + 9 matrix and right-hand side sums per texel, then the 4 noise sums.
// 0 = the plain fit, 1 = the outlier-resistant one around it.
texture2D CRCGIV50_CamSums0 { Width = 15; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamSums1 { Width = 15; Height = 1; Format = RGBA32F; };
sampler2D sCamSums0 { Texture = CRCGIV50_CamSums0; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamSums1 { Texture = CRCGIV50_CamSums1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Texel i of the sums. Sum n of the matrix is element (a, b) of its lower triangle; the right-hand side is column 9, the measured motion.
float4 CamSumTexel(int i, float th[9], bool robust)
{
    int4 n = int4(0, 1, 2, 3) + 4 * i;
    float4 row = floor((sqrt(8.0 * float4(n) + 1.0) - 1.0) * 0.5 + 1.0e-4);
    int4 a = int4(row);
    int4 b = n - a * (a + 1) / 2;
    b = (n >= 45) ? int4(9, 9, 9, 9) : b;
    a = (n >= 45) ? min(n - 45, 8) : a;
    float4 sum = float4(0, 0, 0, 0);
    [loop]
    for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
    {
        float2 g = (float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
        float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
        float2 edge;
        float across;
        g = CamPoint(g, s, edge, across);
        float w = max(s.z, 0.0) * across;                   // this fit takes whole motions only: corners, not edges
        float asp = BUFFER_ASPECT_RATIO;
        float x = g.x * 2.0 - 1.0, y = g.y * 2.0 - 1.0, iz = CamInvDepth(g);
        float rx[10] = { -1.0, -asp * asp * x * x, 0.0, x * y, y / asp, -iz, 0.0, x * iz, x, s.x };
        float ry[10] = { 0.0, -asp * asp * x * y, 1.0, y * y, -x * asp, 0.0, -iz, y * iz, y, s.y };
        float r2 = 0.0;
        if (robust)
        {
            float ex = s.x, ey = s.y;
            [unroll]
            for (int r0 = 0; r0 < 9; r0++)
            {
                ex -= rx[r0] * th[r0];
                ey -= ry[r0] * th[r0];
            }
            r2 = ex * ex + ey * ey;
            float scale = 3.0 * ReShade::PixelSize.y;
            w /= 1.0 + r2 / (scale * scale);
        }
        if (i == 14)
            sum += float4(w * r2, (s.z > 0.0) ? 2.0 : 0.0, 2.0 * w, 2.0 * w * w);
        else
            sum += w * (float4(rx[a.x], rx[a.y], rx[a.z], rx[a.w]) * float4(rx[b.x], rx[b.y], rx[b.z], rx[b.w])
                      + float4(ry[a.x], ry[a.y], ry[a.z], ry[a.w]) * float4(ry[b.x], ry[b.y], ry[b.z], ry[b.w]));
    }
    return sum;
}

// The sums as CamSolve takes them.
void CamLoadSums(sampler2D src, out float v[CAM_SUMS])
{
    [unroll]
    for (int i = 0; i < 13; i++)
    {
        float4 s = tex2Dfetch(src, int2(i, 0));
        v[4 * i] = s.x;
        v[4 * i + 1] = s.y;
        v[4 * i + 2] = s.z;
        v[4 * i + 3] = s.w;
    }
    float4 last = tex2Dfetch(src, int2(13, 0));
    float4 noise = tex2Dfetch(src, int2(14, 0));
    v[52] = last.x;
    v[53] = last.y;
    v[54] = noise.x;
    v[55] = noise.y;
    v[56] = noise.z;
    v[57] = noise.w;
}

float4 PS_CamSums0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float th[9] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    return CamSumTexel(int(pos.x), th, false);
}

float4 PS_CamSums1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float v[CAM_SUMS];
    float th[9];
    CamLoadSums(sCamSums0, v);
    CamSolve(v, th);
    return CamSumTexel(int(pos.x), th, true);
}

'''

TURN = '''
// The sums of the camera pose's fit, 7 x 1: four of the CAM_TURN_SUMS sums per texel. The rounds write the two textures in turn.
texture2D CRCGIV50_TurnSumsA { Width = 7; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_TurnSumsB { Width = 7; Height = 1; Format = RGBA32F; };
sampler2D sTurnSumsA { Texture = CRCGIV50_TurnSumsA; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sTurnSumsB { Texture = CRCGIV50_TurnSumsB; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// The answer of the round that wrote 'src', and the weight behind it.
void CamTurnAnswer(sampler2D src, out float p[6], out float n)
{
    float q[CAM_TURN_SUMS];
    [unroll]
    for (int i = 0; i < 7; i++)
    {
        float4 s = tex2Dfetch(src, int2(i, 0));
        q[4 * i] = s.x;
        q[4 * i + 1] = s.y;
        q[4 * i + 2] = s.z;
        q[4 * i + 3] = s.w;
    }
    n = q[27];
    CamTurnSolve(q, p);
}

// Texel i of round 'it': four sums over the grid points, against the last round's answer p.
float4 CamTurnTexel(int i, float p[6], int it)
{
    // Sum n of the matrix is element (a, b) of its lower triangle; the right-hand side is column 6, the measured motion; the last is the weight.
    int4 n = int4(0, 1, 2, 3) + 4 * i;
    float4 row = floor((sqrt(8.0 * float4(n) + 1.0) - 1.0) * 0.5 + 1.0e-4);
    int4 a = int4(row);
    int4 b = n - a * (a + 1) / 2;
    b = (n >= 21) ? int4(6, 6, 6, 6) : b;
    a = (n >= 21) ? min(n - 21, 5) : a;
    float4 sum = float4(0, 0, 0, 0);
    [loop]
    for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
    {
        float ja[7], jb[7];
        float2 w = CamTurnRows((float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H), p, it, ja, jb);
        float4 q = w.x * (float4(ja[a.x], ja[a.y], ja[a.z], ja[a.w]) * float4(ja[b.x], ja[b.y], ja[b.z], ja[b.w])
                 + w.y * float4(jb[a.x], jb[a.y], jb[a.z], jb[a.w]) * float4(jb[b.x], jb[b.y], jb[b.z], jb[b.w]));
        if (i == 6)
            q.w = w.x;
        sum += q;
    }
    return sum;
}

float4 PS_CamTurn0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    float p[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    return CamTurnTexel(int(pos.x), p, 0);
}

float4 PS_CamTurn1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    float p[6];
    float n;
    CamTurnAnswer(sTurnSumsA, p, n);
    return CamTurnTexel(int(pos.x), p, 1);
}

float4 PS_CamTurn2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    float p[6];
    float n;
    CamTurnAnswer(sTurnSumsB, p, n);
    return CamTurnTexel(int(pos.x), p, 2);
}

float4 PS_CamTurn3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    float p[6];
    float n;
    CamTurnAnswer(sTurnSumsA, p, n);
    return CamTurnTexel(int(pos.x), p, 3);
}

'''


def split_camera_fit(t):
    """The loops of PS_CamMotion and PS_CamPose over the grid points replaced by the passes above."""
    def once(pattern, new):
        nonlocal t
        t, n = re.subn(pattern, lambda m: new, t, flags=re.S | re.M)
        if n != 1:
            raise SystemExit('pixel_camera: %d matches of %r' % (n, pattern))
    once(r'^// The fit in one pixel: .*?(?=^float4 PS_CamMotion\()', RESOURCES.lstrip('\n') +
         '// The fit, solved from the sums of the two passes above. Each of the first four texels solves the same system; the fifth holds the\n'
         "// camera cut and speed, the sixth the frame's sub-pixel shift of the colour. The solve runs only while something reads it\n"
         '// (CamNeeded); the cut, the speed and the shift always.\n')
    once(r'    \[unroll\]\n    for \(int i0 = 0; i0 < 9; i0\+\+\)\n        th\[i0\] = 0\.0;\n    \[loop\]\n    for \(int it = 0; it < 2; it\+\+\)\n    \{.*?\n    \}\n(?=    return CamExport)',
         '    CamLoadSums(sCamSums1, v);\n    CamSolve(v, th);\n')
    once(r'^(?=    pass CamMotion )',
         '    pass CamSums0     { VertexShader = PostProcessVS; PixelShader = PS_CamSums0;     RenderTarget = CRCGIV50_CamSums0; }\n'
         '    pass CamSums1     { VertexShader = PostProcessVS; PixelShader = PS_CamSums1;     RenderTarget = CRCGIV50_CamSums1; }\n')
    if '#define CAM_TURN_ROUNDS 4\n' not in t:
        raise SystemExit('pixel_camera: the pose fit no longer has four rounds')
    once(r"^// The compute build runs the fit as one 16 x 9 thread group instead[^\n]*\n(?=float4 PS_CamPose\()", TURN.lstrip('\n') +
         '// The pose from the answer of the last round above.\n')
    once(r'    float p\[6\] = \{[^\n]*\n    float n = 0\.0;\n    \[loop\]\n    for \(int it = 0; it < CAM_TURN_ROUNDS; it\+\+\)\n    \{.*?\n    \}\n(?=    return CamPoseMove)',
         '    float p[6];\n    float n;\n    CamTurnAnswer(sTurnSumsB, p, n);\n')
    once(r'^(?=    pass CamPose )', ''.join(
        '    pass CamTurn%d     { VertexShader = PostProcessVS; PixelShader = PS_CamTurn%d;     RenderTarget = CRCGIV50_TurnSums%s; }\n' % (i, i, 'AB'[i % 2])
        for i in range(4)))
    return t
