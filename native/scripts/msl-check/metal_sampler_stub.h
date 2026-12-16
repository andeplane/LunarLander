// Sampler configuration and per-sample options accepted by the texture stand-ins.
#pragma once
#include "metal_math_stub.h"

namespace metal {
enum class filter { nearest, linear };
enum class mip_filter { none, nearest, linear };
enum class address { repeat, mirrored_repeat, clamp_to_edge, clamp_to_zero, clamp_to_border };
struct max_anisotropy { constexpr max_anisotropy(int) {} };

// Distinct option types retain the constructor signatures of the corresponding MSL types.
enum class sample_option_kind { gradient, bias, level };
template<sample_option_kind Kind, class... Args> struct sample_option {
    sample_option(Args...);
};
using gradient2d = sample_option<sample_option_kind::gradient, float2, float2>;
using bias = sample_option<sample_option_kind::bias, float>;
using level = sample_option<sample_option_kind::level, float>;
}
