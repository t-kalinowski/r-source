#include <Rcpp.h>

extern "C" SEXP rcpp_sum(SEXP x)
{
    const double value = Rcpp::sum(Rcpp::NumericVector(x));
    return Rcpp::wrap(value);
}
