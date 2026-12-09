"""All-reduce test across the visible GPUs (run with torchrun inside the engine image).
Prints P2P status per pair and the measured all-reduce bus bandwidth; exits non-zero on error or wrong result."""
import os, time, torch, torch.distributed as dist
dist.init_process_group("nccl"); r = dist.get_rank(); w = dist.get_world_size()
torch.cuda.set_device(r)
if r == 0:
    for i in range(w):
        for j in range(w):
            if i < j: print(f"p2p {i}<->{j}: {'yes' if torch.cuda.can_device_access_peer(i, j) else 'no'}", flush=True)
x = torch.ones(64 * 1024 * 1024, device="cuda")            # 256 MB of fp32
for _ in range(3): dist.all_reduce(x); x.fill_(1)
torch.cuda.synchronize(); n = 10; t = time.time()
for _ in range(n): dist.all_reduce(x)
torch.cuda.synchronize(); dt = (time.time() - t) / n
ok = torch.allclose(x, torch.full_like(x, float(w) ** n))
busbw = x.numel() * 4 * 2 * (w - 1) / w / dt / 1e9
if r == 0: print(f"world={w} allreduce 256MB: {dt*1000:.1f} ms, bus bandwidth {busbw:.1f} GB/s, result {'correct' if ok else 'WRONG'}", flush=True)
dist.destroy_process_group()
raise SystemExit(0 if ok else 1)
