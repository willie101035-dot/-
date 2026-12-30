import numpy as np
import onnxruntime as ort

image = np.fromfile("resnet50.input.f32",dtype="<f4").reshape(1,3,224,224)
actual = np.fromfile("conv1_actual.i32",dtype="<i4").reshape(1,64,112,112)
scale = np.fromfile("conv1_scale.f32",dtype="<f4").reshape(1,64,1,1)
feature = actual.astype(np.float32)*scale
def run(path, x):
    s = ort.InferenceSession(path,providers=["CPUExecutionProvider"])
    return s.run(None,{s.get_inputs()[0].name:x})[0].reshape(-1)
cpu = run("resnet50_normalized.onnx",image)
fpga = run("resnet50_suffix.onnx",feature)
c = np.argsort(cpu)[-5:][::-1]
f = np.argsort(fpga)[-5:][::-1]
for name, idx, scores in [("CPU",c,cpu),("FPGA",f,fpga)]:
    print(name)
    for i in idx: print("Class:",i,"Logit:",scores[i])
print("Top-1 match:",c[0]==f[0])
print("Top-5 overlap:",len(set(c)&set(f)),"/ 5")
print("Mean absolute score error:",np.mean(np.abs(cpu-fpga)))
