///|
/// What the log density reads of the joint prior of the log ROIs of each
/// group of media (MODEL.md "Groups of media"): the channels pooled, per pool
/// `rho / (1 + (n - 1) rho)` and the log of its normalising constant, and the
/// pool of each channel (-1 for none).
priv struct GroupPrior {
  pools : Array[FixedArray[Int32]]
  shrink : FixedArray[Double]
  log_norm : FixedArray[Double]
  pool_of : FixedArray[Int32]
}

///|
/// The joint prior of the groups `group` (one per channel, -1 for none) with
/// the correlation `group_rho`, over the channels with an ROI and their
/// `roi_sd`.
fn group_prior(
  group : FixedArray[Int32],
  group_rho : Double,
  is_share : FixedArray[Bool],
  roi_sd : FixedArray[Double],
) -> GroupPrior {
  let pools = pooled(group, group_rho, is_share)
  let pool_of = FixedArray::make(is_share.length(), -1)
  for g, members in pools {
    for i in members {
      pool_of[i] = g
    }
  }
  {
    pools,
    shrink: FixedArray::makei(pools.length(), g => {
      let n = pools[g].length().to_double()
      group_rho / (1.0 + (n - 1.0) * group_rho)
    }),
    log_norm: FixedArray::makei(pools.length(), g => {
      let members = pools[g]
      let n = members.length().to_double()
      let mut out = -n * @num.LOG_SQRT_2PI -
        0.5 *
        (
          (n - 1.0) * @num.log(1.0 - group_rho) +
          @num.log(1.0 + (n - 1.0) * group_rho)
        )
      for i in members {
        out -= @num.log(roi_sd[i])
      }
      out
    }),
    pool_of,
  }
}

///|
/// The channels whose log ROIs share a joint prior (MODEL.md "Groups of
/// media"): for each group, in the order of their numbers, with at least two
/// channels with an ROI, those channels in order; none when `group_rho` is 0.
fn pooled(
  group : FixedArray[Int32],
  group_rho : Double,
  is_share : FixedArray[Bool],
) -> Array[FixedArray[Int32]] {
  let out = []
  if group_rho == 0.0 {
    return out
  }
  let numbers : Array[Int32] = []
  for g in group {
    if g >= 0 && !numbers.contains(g) {
      numbers.push(g)
    }
  }
  numbers.sort()
  for g in numbers {
    let members = []
    for i, of in group {
      if of == g && !is_share[i] {
        members.push(i)
      }
    }
    if members.length() >= 2 {
      out.push(FixedArray::from_array(members))
    }
  }
  out
}
