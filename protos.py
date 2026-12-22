"""protos.py <mach-o> <out-dir>: write the protobuf file descriptors embedded in the arm64 slice as .proto files + all.fds"""
import sys
from pathlib import Path

sys.path.insert(0, "C:/Users/kurt/ios-tools")
from google.protobuf import descriptor_pb2 as pb
from macport import thin

TYPES = {v: k[5:].lower() for k, v in pb.FieldDescriptorProto.Type.items()}
LABEL = {1: "optional", 2: "required", 3: "repeated"}


def varint(d, p):
    v = s = 0
    while True:
        b = d[p]
        p += 1
        v |= (b & 127) << s
        s += 7
        if b < 128:
            return v, p


def length(d, p):
    """walk FileDescriptorProto fields until something that cannot be one"""
    start, last = p, 0
    while p < len(d):
        tag = d[p]
        field, wire = tag >> 3, tag & 7
        if wire == 0 and field in (10, 11):
            _, p = varint(d, p + 1)
        elif wire == 2 and 1 <= field <= 12 and field >= min(last, 10) or wire == 2 and field in (4, 5, 6, 7, 8, 9):
            n, q = varint(d, p + 1)
            if n > 4 << 20:
                break
            p = q + n
        else:
            break
        last = field
        yield p - start


def text(m, ind=""):
    out = [ind + "message %s {" % m.name]
    for e in m.enum_type:
        out += enum(e, ind + "\t")
    for n in m.nested_type:
        out += text(n, ind + "\t")
    for f in m.field:
        t = f.type_name.lstrip(".") or TYPES[f.type]
        d = " [default = %s]" % f.default_value if f.default_value else ""
        out.append("%s\t%s %s %s = %d%s;" % (ind, LABEL[f.label], t, f.name, f.number, d))
    return out + [ind + "}"]


def enum(e, ind=""):
    return [ind + "enum %s {" % e.name] + ["%s\t%s = %d;" % (ind, v.name, v.number) for v in e.value] + [ind + "}"]


if __name__ == "__main__":
    d = bytes(thin(Path(sys.argv[1]).read_bytes()))
    out = Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    found, p = {}, 0
    while (p := d.find(b".proto", p)) >= 0:
        end = p + 6
        for n in range(1, 120):
            s = end - n - 2
            if d[s] == 0x0A and d[s + 1] == n:
                best = None
                for size in length(d, s):
                    f = pb.FileDescriptorProto()
                    try:
                        f.ParseFromString(d[s:s + size])
                    except Exception:
                        continue
                    if f.name.endswith(".proto") and (f.message_type or f.enum_type):
                        best = f
                if best is not None and best.name not in found:
                    found[best.name] = best
                break
        p = end
    fds = pb.FileDescriptorSet(file=found.values())
    (out / "all.fds").write_bytes(fds.SerializeToString())
    for name, f in found.items():
        lines = ["// " + name] + sum((enum(e) for e in f.enum_type), []) + sum((text(m) for m in f.message_type), [])
        (out / name.replace("/", "_")).write_text("\n".join(lines) + "\n", "utf-8")
        print(name, len(f.message_type), "messages")
