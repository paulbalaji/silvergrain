//! Even radial scale polynomials from uniform displacement samples.
pub const Polynomial = [4]f64;

// Project radial displacement, not scale. At r = i/n the basis for
// displacement is (r, r^3, r^5, r^7). The origin contributes zero.
// Orthogonalise these four columns once, keeping each polynomial in
// the original basis as well. Fold the extra r on the input into the
// weights so callers can work directly with scale samples.
pub fn weights(comptime n: usize) [n]Polynomial {
    @setEvalBranchQuota(50000);
    var columns: [4][n]comptime_float = undefined;
    var basis: [4][4]comptime_float = @splat(@splat(0));
    var norm: [4]comptime_float = @splat(0);
    for (0..4) |i| {
        basis[i][i] = 1;
        for (0..n) |j| {
            const r = @as(comptime_float, j + 1) / @as(comptime_float, n);
            columns[i][j] = r;
            for (0..i) |_| columns[i][j] *= r * r;
        }
        for (0..i) |k| {
            var dot: comptime_float = 0;
            for (0..n) |j| dot += columns[i][j] * columns[k][j];
            const a = dot / norm[k];
            for (0..n) |j| columns[i][j] -= a * columns[k][j];
            for (0..4) |j| basis[i][j] -= a * basis[k][j];
        }
        for (columns[i]) |x| norm[i] += x * x;
    }
    var result: [n]Polynomial = undefined;
    for (0..n) |j| {
        const r = @as(comptime_float, j + 1) / @as(comptime_float, n);
        for (0..4) |i| {
            var w: comptime_float = 0;
            for (0..4) |k| w += columns[k][j] * basis[k][i] / norm[k];
            result[j][i] = r * w;
        }
    }
    return result;
}

// Sony uses the same uniform grid for lateral and common-plane
// displacements. Only their fixed-point units differ.
pub fn fromKnots(table: [16]i16, comptime divisor: f64) Polynomial {
    const projection = comptime weights(15);
    var scale: Polynomial = @splat(0);
    for (projection, table[1..]) |row, sample| {
        const delta = @as(f64, @floatFromInt(sample)) / divisor;
        for (&scale, row) |*v, weight| v.* += delta * weight;
    }
    scale[0] += 1;
    return scale;
}
