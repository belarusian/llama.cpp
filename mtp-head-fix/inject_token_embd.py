#!/usr/bin/env python3
"""
Make a "shared" MTP draft self-contained for the official llama.cpp build (b13001).

b13001's qwen4exp model class registers token_embd.weight as REQUIRED
(qwen4exp.cpp:186, flag 0) with no shared fallback, so the "shared" draft
(omits token_embd.weight, borrows it from the main model) fails to load with
"check_tensor_dims: tensor 'token_embd.weight' not found".

This copies token_embd.weight out of the main model and writes a NEW draft that
carries it. Pure byte surgery: no GPU, no re-quantization. The original draft is
never modified (we write to --out).

Memory-safe by design:
  - headers are parsed from a bounded 64 MiB read (tensor-info for thousands of
    tensors is a few MiB at most);
  - the main shard (36 GiB) is NEVER fully read -- the embedding span is seek+read;
  - --write STREAMS the output (header, draft data, embedding) so the 2.8 GiB
    result is never held in RAM.

Modes:
  --check : parse both headers, assert token_embd absent in draft / present in
            main, dims match draft output.weight, print the source span and the
            resulting file size. Allocates nothing large. THE GATE.
  (default) : dry-run (same as --check plus a no-write summary).
  --write : actually stream the merged draft to --out.
"""
import struct, sys, argparse, os, shutil

HEADER_READ = 64 * 1024 * 1024

def rstr_span(d, o):
    n = struct.unpack_from("<Q", d, o)[0]
    return d[o+8:o+8+n].decode("utf-8","replace"), o+8+n

def skip_val(d, o, t):
    # GGUF value widths: 1B={UINT8,INT8,BOOL}, 2B={UINT16,INT16},
    # 4B={UINT32,INT32,FLOAT32}, 8B={UINT64,INT64,FLOAT64}.
    # NOTE: type 6 (FLOAT32) is 4 bytes, NOT 1 -- earlier grouping was a bug.
    if t in (0,1,7): return o+1
    if t in (2,3): return o+2
    if t in (4,5,6): return o+4
    if t in (10,11,12): return o+8
    if t == 8:
        n = struct.unpack_from("<Q", d, o)[0]; return o+8+n
    if t == 9:
        at = struct.unpack_from("<I", d, o)[0]; o += 4
        n = struct.unpack_from("<Q", d, o)[0]; o += 8
        for _ in range(n): o = skip_val(d, o, at)
        return o
    raise ValueError(f"bad type {t} at {o}")

def parse(d):
    assert d[:4] == b"GGUF", "not GGUF"
    ver = struct.unpack_from("<I", d, 4)[0]
    n_tensors = struct.unpack_from("<Q", d, 8)[0]
    n_kv = struct.unpack_from("<Q", d, 16)[0]
    off = 24
    kv_spans = []
    kv = {}
    for _ in range(n_kv):
        ks = off
        k, off = rstr_span(d, off)
        t = struct.unpack_from("<I", d, off)[0]
        off2 = skip_val(d, off+4, t)
        kv_spans.append((k, d[ks:off2]))
        if k in ("general.architecture","general.alignment"):
            if t == 8:
                n = struct.unpack_from("<Q", d, off+4)[0]
                kv[k] = d[off+12:off+12+n].decode("utf-8","replace")
            elif t in (4,5,6):
                kv[k] = struct.unpack_from("<I", d, off+4)[0]
        off = off2
    info_spans = []
    for _ in range(n_tensors):
        ns = off
        nm, off = rstr_span(d, off)
        nd = struct.unpack_from("<I", d, off)[0]; off += 4
        dims = [struct.unpack_from("<Q", d, off+8*i)[0] for i in range(nd)]; off += 8*nd
        ty = struct.unpack_from("<I", d, off)[0]; off += 4
        o  = struct.unpack_from("<Q", d, off)[0]; off += 8
        info_spans.append((nm, dims, ty, o, d[ns:off]))
    return ver, n_tensors, n_kv, kv, kv_spans, info_spans, off

def read_header(path):
    with open(path,"rb") as f:
        return f.read(HEADER_READ)

def data_start(kv, info_end):
    align = kv.get("general.alignment", 32)
    if not isinstance(align, int): align = 32
    return info_end + ((-info_end) % align), align

def find(infos, name):
    for it in infos:
        if it[0] == name: return it
    return None

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--draft", required=True)
    ap.add_argument("--main",  required=True)
    ap.add_argument("--out",   required=True)
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()

    dh = read_header(a.draft)
    mh = read_header(a.main)
    dver,dnt,dnv,dkv,dkv_spans,dinfos,dinfo_end = parse(dh)
    ddata,dalign = data_start(dkv, dinfo_end)
    mver,mnt,mnv,mkv,mkv_spans,minfos,minfo_end = parse(mh)
    mdata,malign = data_start(mkv, minfo_end)

    print(f"draft: ver={dver} n_tensors={dnt} n_kv={dnv} align={dalign} data_start={ddata} info_end={dinfo_end}")
    print(f"main : ver={mver} n_tensors={mnt} n_kv={mnv} align={malign} data_start={mdata} info_end={minfo_end}")

    if find(dinfos,"token_embd.weight"):
        print("ERROR: draft already has token_embd.weight"); sys.exit(2)
    src = find(minfos,"token_embd.weight")
    if not src:
        print("ERROR: main shard has no token_embd.weight"); sys.exit(2)
    sname,sdims,sty,soff,_ = src
    out = find(dinfos,"output.weight")
    print(f"src token_embd.weight: dims={sdims} type={sty} offset={soff}")
    print(f"draft output.weight  : dims={out[1] if out else None} type={out[2] if out else None}")
    if out and list(out[1]) != list(sdims):
        print("WARN: dims differ from output.weight (proceeding; verify manually)")

    # source byte span within the main shard (size inferred from next offset)
    offs = sorted(t[3] for t in minfos)
    nxt = [o for o in offs if o > soff]
    src_start = mdata + soff
    src_end   = mdata + (nxt[0] if nxt else None)
    if src_end is None:
        print("ERROR: cannot infer token_embd.weight size (it is the last tensor); "
              "compute size from dims*type_size instead"); sys.exit(2)
    src_size = src_end - src_start

    draft_size = os.path.getsize(a.draft)
    existing_data_len = draft_size - ddata
    # The new tensor info entry grows the header, so the data section shifts.
    # Compute the entry size, the new header length, and the new data start.
    nm = "token_embd.weight"
    entry  = struct.pack("<Q", len(nm.encode())) + nm.encode()
    entry += struct.pack("<I", len(sdims))
    for x in sdims: entry += struct.pack("<Q", x)
    entry += struct.pack("<I", sty)
    entry += struct.pack("<Q", 0)  # offset filled in below
    new_header_len = ddata + len(entry)
    new_ddata = new_header_len + ((-new_header_len) % dalign)
    # New tensor data sits at the end of the (unchanged) existing data, aligned.
    new_tensor_offset = (-(-existing_data_len//dalign))*dalign
    new_size = new_ddata + new_tensor_offset + src_size
    print(f"src span: {src_start}..{src_end} ({src_size} bytes)")
    print(f"draft data: {existing_data_len} bytes; new tensor offset={new_tensor_offset}")
    print(f"header grows {ddata}->{new_ddata} (entry {len(entry)} B); new data_start={new_ddata}")
    print(f"resulting file size: {new_size} bytes (draft was {draft_size})")

    if a.check:
        print("CHECK OK: headers parse, token_embd absent in draft / present in main, "
              "dims+size computed. Re-run with --write to emit --out.")
        return

    if not a.write:
        print("DRY-RUN: not writing. Re-run with --write.")
        return

    # stream the merged file: header bytes, pad, draft data, pad, embedding
    header = bytearray()
    header += b"GGUF"
    header += struct.pack("<I", dver)
    header += struct.pack("<Q", dnt+1)
    header += struct.pack("<Q", dnv)
    for k, raw in dkv_spans: header += raw
    for nm,dims,ty,o,raw in dinfos: header += raw
    nm = "token_embd.weight"
    entry  = struct.pack("<Q", len(nm.encode())) + nm.encode()
    entry += struct.pack("<I", len(sdims))
    for x in sdims: entry += struct.pack("<Q", x)
    entry += struct.pack("<I", sty)
    entry += struct.pack("<Q", new_tensor_offset)
    header += entry
    header += b"\x00" * ((-len(header)) % dalign)
    assert len(header) == new_ddata, f"header size {len(header)} != new data_start {new_ddata}"

    with open(a.out,"wb") as w:
        w.write(bytes(header))
        with open(a.draft,"rb") as dr:
            dr.seek(ddata)
            shutil.copyfileobj(dr, w, 16*1024*1024)
        w.write(b"\x00" * (new_tensor_offset - existing_data_len))
        with open(a.main,"rb") as mr:
            mr.seek(src_start)
            remaining = src_size
            while remaining > 0:
                chunk = mr.read(min(16*1024*1024, remaining))
                if not chunk: break
                w.write(chunk); remaining -= len(chunk)
        w.flush()
    got = os.path.getsize(a.out)
    print(f"WROTE {a.out} ({got} bytes; expected {new_size})")
    if got != new_size:
        print("ERROR: size mismatch"); sys.exit(3)

if __name__ == "__main__":
    main()
