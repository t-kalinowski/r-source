// Compile once with unmodified R. Exercise three packages that supply C++ headers.
#include <boost/math/special_functions/factorials.hpp>
#include <stan/math/prim/fun/log1p_exp.hpp>
#include <cpp11.hpp>

extern "C" SEXP boost_factorial(SEXP n)
{
    return Rf_ScalarReal(boost::math::factorial<double>(Rf_asInteger(n)));
}

extern "C" SEXP cpp11_add(SEXP n)
{
    return cpp11::as_sexp(cpp11::as_cpp<int>(n) + 1);
}

extern "C" SEXP stan_log1p_exp(SEXP x)
{
    return Rf_ScalarReal(stan::math::log1p_exp(Rf_asReal(x)));
}
