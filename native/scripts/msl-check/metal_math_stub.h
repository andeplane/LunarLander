// Scalar, vector and matrix declarations for the host-side Metal syntax check.
#pragma once
#include <type_traits>

typedef unsigned int uint;
typedef unsigned short ushort;
#define VEC(T, N) typedef T T##N __attribute__((ext_vector_type(N)));
VEC(float,2) VEC(float,3) VEC(float,4)
typedef int int2 __attribute__((ext_vector_type(2)));
typedef int int3 __attribute__((ext_vector_type(3)));
typedef int int4 __attribute__((ext_vector_type(4)));
typedef uint uint2 __attribute__((ext_vector_type(2)));
typedef uint uint3 __attribute__((ext_vector_type(3)));
typedef uint uint4 __attribute__((ext_vector_type(4)));
typedef float half;
typedef float2 half2; typedef float3 half3; typedef float4 half4;
typedef float3 packed_float3;
typedef float4 packed_float4;
typedef float2 packed_float2;

namespace metal {
// Math functions return the first vector argument or, for scalars, the first argument.
template<class T> struct vector_traits {
    static constexpr bool is_vector = false;
    using element = T;
};
#define VECTOR_TRAITS(V, E) template<> struct vector_traits<V> { \
    static constexpr bool is_vector = true; using element = E; \
};
VECTOR_TRAITS(float2, float) VECTOR_TRAITS(float3, float) VECTOR_TRAITS(float4, float)
VECTOR_TRAITS(int2, int) VECTOR_TRAITS(int3, int) VECTOR_TRAITS(int4, int)
VECTOR_TRAITS(uint2, uint) VECTOR_TRAITS(uint3, uint) VECTOR_TRAITS(uint4, uint)
#undef VECTOR_TRAITS

template<class T> using value_type = std::remove_const_t<std::remove_reference_t<T>>;
template<class T> using element_type = typename vector_traits<value_type<T>>::element;
template<class A, class B> using promoted = std::conditional_t<
    vector_traits<value_type<A>>::is_vector || !vector_traits<value_type<B>>::is_vector,
    value_type<A>, value_type<B>>;

#define G1(name) template<class A> value_type<A> name(A);
#define G2(name) template<class A, class B> promoted<A, B> name(A, B);
#define G3(name) template<class A, class B, class C> promoted<A, promoted<B, C>> name(A, B, C);
G1(abs) G1(floor) G1(ceil) G1(fract) G1(sqrt) G1(rsqrt) G1(exp) G1(exp2) G1(log) G1(log2) G1(sin) G1(cos) G1(tan)
G1(asin) G1(acos) G1(atan) G1(saturate) G1(normalize) G1(sign) G1(dfdx) G1(dfdy) G1(fwidth) G1(round) G1(trunc)
G2(pow) G2(atan2) G2(min) G2(max) G2(fmod) G2(step) G2(reflect) G2(cross) G2(fmin) G2(fmax)
G3(clamp) G3(mix) G3(smoothstep) G3(fma)
template<class A> element_type<A> length(A);
template<class A, class B> element_type<A> distance(A, B);
template<class A, class B> element_type<A> dot(A, B);
template<class A, class B, class C> promoted<A, B> select(A, B, C);
template<class A> bool all(A);
template<class A> bool any(A);
void discard_fragment();

template<class V, int C> struct matrix {
    V c[C];
    matrix();
    template<class... T> explicit matrix(T...);
    V& operator[](int);
    const V& operator[](int) const;
};
typedef matrix<float2, 2> float2x2;
typedef matrix<float3, 3> float3x3;
typedef matrix<float4, 4> float4x4;
typedef matrix<float4, 3> float3x4;
// mat * column vector, row vector * mat, mat * mat, mat * scalar
float2 operator*(const float2x2&, float2); float2 operator*(float2, const float2x2&);
float3 operator*(const float3x3&, float3); float3 operator*(float3, const float3x3&);
float4 operator*(const float4x4&, float4); float4 operator*(float4, const float4x4&);
float2x2 operator*(const float2x2&, const float2x2&); float3x3 operator*(const float3x3&, const float3x3&);
float4x4 operator*(const float4x4&, const float4x4&);
float2x2 operator*(const float2x2&, float); float3x3 operator*(const float3x3&, float); float4x4 operator*(const float4x4&, float);
float4x4 transpose(const float4x4&); float3x3 transpose(const float3x3&); float2x2 transpose(const float2x2&);
}

// Vector "constructors" (the checker rewrites floatN( into make_floatN( ). Any mix of scalars and vectors.
#define MAKE(T) template<class... A> T make_##T(A...);
MAKE(float2) MAKE(float3) MAKE(float4) MAKE(int2) MAKE(int3) MAKE(int4) MAKE(uint2) MAKE(uint3) MAKE(uint4)
MAKE(half2) MAKE(half3) MAKE(half4)
