import Leanassay
import Leanbolt.BodyLimit

open Leanbolt

set_option assay.failOnHole true

#assay exceedsLimit using
  fits_iff
  split_limit
