#!/usr/bin/env python3
"""
Make an MTP draft carry its OWN LM head (output.weight) for the official
llama.cpp build (b13001).

ROOT CAUSE this fixes (the 0.00000 draft-acceptance bug):
  The official build's qwen4exp graph_mtp ends with
      res->t_logits = build_lora_mm(model.output, cur)
  i.e. it projects the MTP hidden state through model.output (the LM head).
  model.output is registered as
      output = create_tensor(OUTPUT, {n_embd,n_vocab}, TENSOR_NOT_REQUIRED);
      if (output == NULL) output = create_tensor(TOKEN_EMBD, weight, DUPLICATED);
  A draft that carries only token_embd.weight (the *input* embedding) and no
  output.weight therefore gets model.output == the input embedding. When the
  target model's LM head is UNTIED from its input embedding (this model:
  output.weight is IQ4_XS, token_embd.weight is Q8_0 -- different tensors),
  the draft's logits are computed against the WRONG matrix -> garbage -> the
  target rejects every draft token -> "draft acceptance = 0.00000".

  The fork build (b11098) sidesteps this by borrowing the target's output.weight
  at runtime (qwen4exp_shared_model(..., "output.weight")); the official build
  has no such borrow path, so the draft must carry output.weight itself.

This copies output.weight out of the main model and writes a NEW draft that
carries it. Pure byte surgery: no GPU, no re-quantization. The original draft
is never modified (we write to --out). Same memory-safe design as
inject_token_embd.py: bounded header read, seek+read of the source span,
streamed output.

Modes:
  --check : parse both headers, assert output.weight absent in draft / present
            in main, dims match the draft's vocab, print the source span and the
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
    ap.add_argument("--main",  required=True, help="main model shard that HOLDS output.weight")
    ap.add_argument("--out",   required=True)
    ap.add_argument("--tensor", default="output.weight")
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

    if find(dinfos, a.tensor):
        print(f"ERROR: draft already has {a.tensor}"); sys.exit(2)
    src = find(minfos, a.tensor)
    if not src:
        print(f"ERROR: main shard has no {a.tensor} (point --main at the shard that holds it)"); sys.exit(2)
    sname,sdims,sty,soff,_ = src
    print(f"src {a.tensor}: dims={sdims} type={sty} offset={soff}")

    # sanity: the head must match the draft's vocab (token_embd second dim)
    tok = find(dinfos, "token_embd.weight")
    if tok and len(tok[1]) == 2 and len(sdims) == 2:
        if list(tok[1]) != list(sdims):
            print(f"WARN: {a.tensor} dims {sdims} differ from draft token_embd dims {tok[1]} (proceeding; verify manually)")
        else:
            print(f"OK: {a.tensor} dims match the draft's token_embd dims {sdims}")

    # source byte span within the main shard (size inferred from next offset)
    offs = sorted(t[3] for t in minfos)
    nxt = [o for o in offs if o > soff]
    src_start = mdata + soff
    src_end   = mdata + (nxt[0] if nxt else None)
    if src_end is None:
        print(f"ERROR: cannot infer {a.tensor} size (it is the last tensor); compute from dims*type_size"); sys.exit(2)
    src_size = src_end - src_start

    draft_size = os.path.getsize(a.draft)
    existing_data_len = draft_size - ddata
    nm = a.tensor
    entry  = struct.pack("<Q", len(nm.encode())) + nm.encode()
    entry += struct.pack("<I", len(sdims))
    for x in sdims: entry += struct.pack("<Q", x)
    entry += struct.pack("<I", sty)
    entry += struct.pack("<Q", 0)
    new_header_len = dinfo_end + len(entry)
    new_ddata = new_header_len + ((-new_header_len) % dalign)
    new_tensor_offset = (-(-existing_data_len//dalign))*dalign
    new_size = new_ddata + new_tensor_offset + src_size
    print(f"src span: {src_start}..{src_end} ({src_size} bytes)")
    print(f"draft data: {existing_data_len} bytes; new tensor offset={new_tensor_offset}")
    print(f"header grows {ddata}->{new_ddata} (entry {len(entry)} B); new data_start={new_ddata}")
    print(f"resulting file size: {new_size} bytes (draft was {draft_size})")

    if a.check:
        print(f"CHECK OK: headers parse, {a.tensor} absent in draft / present in main, "
              "dims+size computed. Re-run with --write to emit --out.")
        return

    if not a.write:
        print("DRY-RUN: not writing. Re-run with --write.")
        return

    header = bytearray()
    header += b"GGUF"
    header += struct.pack("<I", dver)
    header += struct.pack("<Q", dnt+1)
    header += struct.pack("<Q", dnv)
    for k, raw in dkv_spans: header += raw
    for nm,dims,ty,o,raw in dinfos: header += raw
    nm = a.tensor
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
