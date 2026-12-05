import simd

// Параметры инструментов для фрагментного шейдера. Передаются каждой отрисовкой через setFragmentBytes.
//
// Раскладка (80 байт, пять float4 подряд, без скрытых выравниваний): должна совпадать
// с MonitorUniforms в MSL ниже. Только SIMD4<Float>, чтобы Swift и Metal выравнивали одинаково.
//   texelAndLevels = (1/ширина текстуры, 1/высота текстуры, порог пиков, порог зебры)
//   peakingColor   = (r, g, b, пики включены: 1 или 0)
//   flags          = (зебра включена: 1/0, ложный цвет включён: 1/0, LUT включён: 1/0,
//                     подъём HDR: 0 = выкл, иначе множитель линейного света ≥ 1)
//   lutDomainMin   = (DOMAIN_MIN r, g, b, размер LUT N)
//   lutDomainMax   = (DOMAIN_MAX r, g, b, резерв)
//
// Файл намеренно не зависит от остальных типов проекта: его целиком компилирует
// проверочный скрипт на macOS (проверка, что текст шейдера собирается).
struct MonitorUniforms: Equatable {
    var texelAndLevels = SIMD4<Float>(0, 0, 0, 1)
    var peakingColor = SIMD4<Float>(0, 0, 0, 0)
    var flags = SIMD4<Float>(0, 0, 0, 0)
    var lutDomainMin = SIMD4<Float>(0, 0, 0, 2)
    var lutDomainMax = SIMD4<Float>(1, 1, 1, 0)
}

// Шейдеры монитора в виде текста: компилируются на устройстве при запуске (device.makeLibrary(source:)).
// Так проект собирается без отдельного компонента Xcode «Metal Toolchain».
enum MonitorShaders {
    static let source = """
#include <metal_stdlib>
using namespace metal;

// Вершина прямоугольника монитора. Раскладка совпадает со Swift-структурой
// MonitorVertex в MetalRenderer.swift: два float2 подряд, шаг 16 байт.
struct MonitorVertex {
    float2 position;   // координаты Metal NDC (-1…1)
    float2 texCoord;   // координаты в текстуре кадра (0…1, начало слева сверху)
};

struct RasterData {
    float4 position [[position]];
    float2 texCoord;
};

// Совпадает со Swift-структурой MonitorUniforms (см. описание раскладки там).
struct MonitorUniforms {
    float4 texelAndLevels;  // xy = размер текселя, z = порог пиков, w = порог зебры
    float4 peakingColor;    // rgb = цвет пиков, a = пики включены
    float4 flags;           // x = зебра, y = ложный цвет, z = LUT, w = подъём HDR (0 = выкл)
    float4 lutDomainMin;    // xyz = DOMAIN_MIN, w = размер LUT N
    float4 lutDomainMax;    // xyz = DOMAIN_MAX
};

// sRGB-кривая → линейный свет (стандартная формула IEC 61966-2-1).
static float3 srgbToLinear(float3 c) {
    float3 low = c / 12.92;
    float3 high = pow((c + 0.055) / 1.055, 2.4);
    return select(high, low, c <= 0.04045);
}

// 3D LUT: вход приводится к 0…1 по DOMAIN, затем сдвиг на полтекселя, чтобы крайние значения
// попадали точно в узлы таблицы (иначе края LUT «съезжают»). Между узлами — линейная интерполяция.
static float3 applyLUT(float3 color, texture3d<float> lut, float4 domainMin, float4 domainMax) {
    constexpr sampler lutSampler(filter::linear, address::clamp_to_edge, coord::normalized);
    float size = max(domainMin.w, 2.0);
    float3 t = clamp((color - domainMin.xyz) / (domainMax.xyz - domainMin.xyz), 0.0, 1.0);
    float3 coord = t * ((size - 1.0) / size) + 0.5 / size;
    return lut.sample(lutSampler, coord).rgb;
}

// Яркость по коэффициентам Rec.709, посчитанная по уже гамма-кодированному цвету JPEG.
// Это яркость «как на экране» (display-referred), а не IRE сцены: цифры близки к IRE,
// но не равны показаниям вейвформа камеры в её лог-профиле.
static float monitorLuma(float3 color) {
    return dot(color, float3(0.2126, 0.7152, 0.0722));
}

// Ложный цвет: собственная ступенчатая шкала приложения, НЕ калиброванный стандарт камеры.
// Пороги по яркости 0…1:
//   < 0.03        фиолетовый      — провал в чёрное
//   0.03…0.10     синий           — почти чёрное, шум
//   0.10…0.38     серый по яркости — тени и до середины
//   0.38…0.48     зелёный         — средне-серый, кожа
//   0.48…0.70     серый по яркости — светлые тона
//   0.70…0.85     жёлтый          — яркое, ещё с деталью
//   0.85…0.97     оранжевый       — близко к пересвету
//   >= 0.97       красный         — пересвет
static float3 falseColor(float luma) {
    if (luma < 0.03) { return float3(0.55, 0.0, 0.75); }
    if (luma < 0.10) { return float3(0.10, 0.30, 1.0); }
    if (luma < 0.38) { return float3(luma); }
    if (luma < 0.48) { return float3(0.20, 0.85, 0.30); }
    if (luma < 0.70) { return float3(luma); }
    if (luma < 0.85) { return float3(1.0, 0.90, 0.10); }
    if (luma < 0.97) { return float3(1.0, 0.55, 0.05); }
    return float3(1.0, 0.10, 0.10);
}

// Зебра: диагональные полосы под 45° в координатах экрана (пиксели), период 24 px (≈8 pt на экране 3x).
// Полосы чередуются: одна тянется на 60% к белому, следующая на 60% к чёрному,
// поэтому видны и на почти белом участке.
static float3 applyZebra(float3 color, float2 screen) {
    const float period = 24.0;
    float phase = fract((screen.x + screen.y) / period);
    float3 target = phase < 0.5 ? float3(1.0) : float3(0.0);
    return mix(color, target, 0.6);
}

// Яркость соседнего текселя исходного кадра.
static float lumaAt(texture2d<float> frame, sampler s, float2 uv, float2 offset) {
    return monitorLuma(frame.sample(s, uv + offset).rgb);
}

// Пики фокуса: оператор Собеля 3×3 по яркости исходной текстуры (не экрана),
// поэтому работают при любом повороте, desqueeze и увеличении.
// Возвращает величину градиента без нормировки (максимум около 5.7).
static float sobelMagnitude(texture2d<float> frame, sampler s, float2 uv, float2 texel) {
    float tl = lumaAt(frame, s, uv, float2(-texel.x, -texel.y));
    float t  = lumaAt(frame, s, uv, float2(0.0, -texel.y));
    float tr = lumaAt(frame, s, uv, float2(texel.x, -texel.y));
    float l  = lumaAt(frame, s, uv, float2(-texel.x, 0.0));
    float r  = lumaAt(frame, s, uv, float2(texel.x, 0.0));
    float bl = lumaAt(frame, s, uv, float2(-texel.x, texel.y));
    float b  = lumaAt(frame, s, uv, float2(0.0, texel.y));
    float br = lumaAt(frame, s, uv, float2(texel.x, texel.y));
    float gx = (tr + 2.0 * r + br) - (tl + 2.0 * l + bl);
    float gy = (bl + 2.0 * b + br) - (tl + 2.0 * t + tr);
    return sqrt(gx * gx + gy * gy);
}

// Вершины приходят готовыми: всю математику поворота, отражений, desqueeze и лупы
// уже посчитал AnamorphicTransform на процессоре, здесь только передаём дальше.
vertex RasterData monitorVertex(uint vertexID [[vertex_id]],
                                constant MonitorVertex *vertices [[buffer(0)]]) {
    RasterData out;
    out.position = float4(vertices[vertexID].position, 0.0, 1.0);
    out.texCoord = vertices[vertexID].texCoord;
    return out;
}

// Один проход: кадр → LUT → ложный цвет → зебра → пики фокуса.
// Ложный цвет и зебра считаются по картинке после LUT (как её видит человек),
// пики — по исходному кадру (в логе границы те же, а считать дешевле).
fragment float4 monitorFragment(RasterData in [[stage_in]],
                                texture2d<float> frame [[texture(0)]],
                                texture3d<float> lut [[texture(1)]],
                                sampler frameSampler [[sampler(0)]],
                                constant MonitorUniforms &uniforms [[buffer(0)]]) {
    float3 base = frame.sample(frameSampler, in.texCoord).rgb;
    if (uniforms.flags.z > 0.5) {
        base = applyLUT(base, lut, uniforms.lutDomainMin, uniforms.lutDomainMax);
    }
    float luma = monitorLuma(base);
    float3 color = base;

    if (uniforms.flags.y > 0.5) {
        color = falseColor(luma);
    }
    if (uniforms.flags.x > 0.5 && luma >= uniforms.texelAndLevels.w) {
        color = applyZebra(color, in.position.xy);
    }
    if (uniforms.peakingColor.a > 0.5) {
        float edge = sobelMagnitude(frame, frameSampler, in.texCoord, uniforms.texelAndLevels.xy);
        if (edge > uniforms.texelAndLevels.z) {
            color = uniforms.peakingColor.rgb;
        }
    }
    // Подъём HDR — самым последним шагом, чтобы зебра и ложный цвет считались как без него.
    // Экран в этом режиме принимает линейный свет: снимаем sRGB-кривую и умножаем на запас яркости.
    if (uniforms.flags.w > 0.0) {
        color = srgbToLinear(clamp(color, 0.0, 1.0)) * uniforms.flags.w;
    }
    return float4(color, 1.0);
}
"""
}
