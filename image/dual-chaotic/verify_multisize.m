% verify_multisize.m
% Reproducible MATLAB benchmark for:
%   "Cryptanalysis of a dual-chaotic system image encryption scheme"
%
% Reproduces:
%   1. Algorithm 1: generalized chosen-plaintext attack with direct
%      label-to-position lookup (Horner's rule) for arbitrary dimensions
%      L = M * N and pixel alphabet size A = 2^b (here 8-bit, A = 256).
%   2. Multi-size grayscale benchmark (256x256, 128x512, 256x512, 512x512;
%      avg. of 5 runs after JIT warm-up) reported in Table 3.
%   3. Boundary-length checks L in {1, 256, 257, 65537} confirming
%      Q(L, A) = 1 + ceil(log_A L) (Propositions 3.7 and 3.11).
%   4. 3-round cascade collapse verification (R = 3 with distinct round
%      keys) empirically confirming Corollary 3.12.
%
% Chaotic generator matches Eqs. (1)-(3) in Section 2.1 (T1 = 4, T2 = 7,
% bounded asymmetric Baker map, affine mapping mu = 3.5699 + (4-3.5699)*x).
% Tested on MATLAB R2025b (25.2.0.2998904).
%
% Usage:
%   run('verify_multisize.m')

rng(42, 'twister');

K1 = [0.2506, 4.0, 0.3245, 0.3125, 0.1045];
K2 = [0.4506, 4.0, 0.6467, 0.3813, 0.2509];

% JIT warm-up
run_single_bench('warmup', 64, 64, K1, K2, 1, false);

fprintf('=== MATLAB %s Multi-Size Benchmark (avg of 5 runs) ===\n', version);
configs = {
    '256x256 grayscale', 256, 256;
    '128x512 grayscale', 128, 512;
    '256x512 grayscale', 256, 512;
    '512x512 grayscale', 512, 512;
};

for c = 1:size(configs, 1)
    run_single_bench(configs{c,1}, configs{c,2}, configs{c,3}, K1, K2, 5, true);
end

fprintf('=== Boundary Checks ===\n');
bounds = {
    '1x1 boundary',     1, 1;
    '16x16 boundary',   16, 16;
    '1x257 boundary',   1, 257;
    '1x65537 boundary', 1, 65537;
};
for b = 1:size(bounds, 1)
    run_single_bench(bounds{b,1}, bounds{b,2}, bounds{b,3}, K1, K2, 1, true);
end

fprintf('=== 3-Round Cascade Collapse Verification ===\n');
K1_r = [
    0.2506, 4.0, 0.3245, 0.3125, 0.1045;
    0.3106, 4.0, 0.4123, 0.2789, 0.1934;
    0.2806, 4.0, 0.5231, 0.3512, 0.2145
];
K2_r = [
    0.4506, 4.0, 0.6467, 0.3813, 0.2509;
    0.4806, 4.0, 0.5912, 0.4211, 0.3072;
    0.4206, 4.0, 0.7123, 0.2954, 0.1823
];
run_multiround_bench('256x256 3-round', 256, 256, K1_r, K2_r);
run_multiround_bench('512x512 3-round', 512, 512, K1_r, K2_r);


function z = gen_improved_logistic(key, L)
    T1 = 4; T2 = 7;
    lam = key(1); mu = key(2); x = key(3); y = key(4); z_cur = key(5);
    z = zeros(1, L);
    for n = 1:L
        if x < lam
            x = x / lam;
            y = lam * y;
        else
            x = (x - lam) / (1.0 - lam);
            y = (1.0 - lam) * y + lam;
        end
        if mod(n, T1) == 0
            mu = 3.5699 + (4.0 - 3.5699) * x;
        end
        if mod(n, T2) == 0
            z_cur = y;
        end
        z_cur = mu * z_cur * (1.0 - z_cur);
        z(n) = z_cur;
    end
end

function [ind, s] = build_round_keys(K1, K2, L)
    z1 = gen_improved_logistic(K1, L);
    z2 = gen_improved_logistic(K2, L);
    [~, ind] = sort(z1, 'ascend');
    s = uint8(mod(floor(z2 * 1e15), 256));
end

function c = oracle_encrypt(p_vec, ind, s)
    L = numel(p_vec);
    r = zeros(1, L, 'uint8');
    r(ind) = p_vec;
    c = bitxor(r, s);
end

function [ek_d, g, k, queries, t_total, t_post] = cpa_recover(enc_fn, L, A)
    t0 = tic;
    if L == 1
        k = 0;
    else
        k = ceil(log(double(L)) / log(double(A)));
    end
    p0 = zeros(1, L, 'uint8');
    ek_d = enc_fn(p0);
    queries = 1;

    t_post = 0.0;
    if k == 0
        tp = tic;
        g = 1;
        t_post = t_post + toc(tp);
    else
        tp = tic;
        P_imgs = zeros(k, L, 'uint8');
        tmp = 0:(L-1);
        for r = k:-1:1
            P_imgs(r, :) = uint8(mod(tmp, A));
            tmp = floor(tmp / A);
        end
        t_post = t_post + toc(tp);

        D_imgs = zeros(k, L, 'uint8');
        for r = 1:k
            cr = enc_fn(P_imgs(r, :));
            queries = queries + 1;
            tp = tic;
            D_imgs(r, :) = bitxor(cr, ek_d);
            t_post = t_post + toc(tp);
        end

        tp = tic;
        g = zeros(1, L);
        for j = 1:L
            val = 0;
            for r = 1:k
                val = val * A + double(D_imgs(r, j));
            end
            g(val + 1) = j;
        end
        t_post = t_post + toc(tp);
    end
    t_total = toc(t0);
end

function run_single_bench(name, M, N, K1, K2, n_runs, verbose)
    L = M * N;
    A = 256;
    [ind, s] = build_round_keys(K1, K2, L);
    enc_fn = @(p) oracle_encrypt(p, ind, s);

    target = uint8(randi([0, 255], 1, L));
    t_enc_sum = 0; t_tot_sum = 0; t_post_sum = 0; t_dec_sum = 0;
    for it = 1:n_runs
        te = tic;
        C = enc_fn(target);
        t_enc_sum = t_enc_sum + toc(te);

        [ek_d, g, k, Q, t_tot, t_post] = cpa_recover(enc_fn, L, A);
        t_tot_sum = t_tot_sum + t_tot;
        t_post_sum = t_post_sum + t_post;

        td = tic;
        D = bitxor(C, ek_d);
        P_rec = D(g);
        t_dec_sum = t_dec_sum + toc(td);

        assert(isequal(target, P_rec), 'Mismatch in %s', name);
    end
    mse = mean((double(target) - double(P_rec)).^2);
    if verbose
        fprintf('%-20s | L=%6d | k=%d | Q=%d | t_rec_tot=%.4fs | t_rec_post=%.4fs | t_dec=%.4fs | t_enc=%.4fs | MSE=%.1f\n', ...
            name, L, k, Q, t_tot_sum/n_runs, t_post_sum/n_runs, t_dec_sum/n_runs, t_enc_sum/n_runs, mse);
    end
end

function run_multiround_bench(name, M, N, K1_r, K2_r)
    L = M * N;
    A = 256;
    R = size(K1_r, 1);
    inds = cell(1, R);
    masks = cell(1, R);
    for t = 1:R
        [inds{t}, masks{t}] = build_round_keys(K1_r(t,:), K2_r(t,:), L);
    end
    enc_fn = @(p) cascade_enc(p, inds, masks, R);
    target = uint8(randi([0, 255], 1, L));
    C = enc_fn(target);
    [ek_d, g, k, Q, t_tot, ~] = cpa_recover(enc_fn, L, A);
    D = bitxor(C, ek_d);
    P_rec = D(g);
    assert(isequal(target, P_rec), 'Multi-round mismatch in %s', name);
    mse = mean((double(target) - double(P_rec)).^2);
    fprintf('%-20s | R=%d | L=%6d | k=%d | Q=%d | t_rec_tot=%.4fs | MSE=%.1f\n', ...
        name, R, L, k, Q, t_tot, mse);
end

function x = cascade_enc(p, inds, masks, R)
    x = p;
    for t = 1:R
        x = oracle_encrypt(x, inds{t}, masks{t});
    end
end
