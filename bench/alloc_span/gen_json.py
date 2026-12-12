# The #942 repro generator, verbatim from the issue: gen_json.py <n> <out.json> (n=343533 gave 74.2 MB)
import json, sys
n, out = int(sys.argv[1]), sys.argv[2]
acc = [{"bufferView": i, "componentType": 5126, "count": 31, "type": "VEC4" if i % 2 else "SCALAR",
        "min": [0.0], "max": [1.2666666507720947]} for i in range(n)]
views = [{"buffer": 0, "byteOffset": i * 496, "byteLength": 496} for i in range(n)]
anims, k = [], 0
while k + 1 < n:
    samplers = [{"input": k + 2 * j, "output": k + 2 * j + 1, "interpolation": "LINEAR"} for j in range(45) if k + 2 * j + 1 < n]
    channels = [{"sampler": j, "target": {"node": j, "path": "rotation"}} for j in range(len(samplers))]
    anims.append({"name": f"clip_{len(anims)}", "samplers": samplers, "channels": channels})
    k += 2 * len(samplers)
doc = {"asset": {"version": "2.0"}, "accessors": acc, "bufferViews": views, "animations": anims,
       "buffers": [{"byteLength": n * 496}]}
open(out, "w").write(json.dumps(doc, separators=(",", ":")))
