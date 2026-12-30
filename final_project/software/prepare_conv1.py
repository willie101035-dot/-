"""Run on WSL with numpy, onnx and onnxruntime; keep the source model unchanged."""
import numpy as np
import onnx
import onnxruntime as ort
from onnx import numpy_helper
from numpy.lib.stride_tricks import sliding_window_view

model = onnx.load("resnet50-v2-7.onnx")
init = {x.name: x for x in model.graph.initializer}
conv = next(n for n in model.graph.node if n.op_type == "Conv")
w = numpy_helper.to_array(init[conv.input[1]])
assert w.shape == (64, 3, 7, 7)
assert len(conv.input) == 2, "Expected bias-free ResNet50 v2 first conv"
inputs = [x for x in model.graph.input if x.name not in init]
del model.graph.input[:]
model.graph.input.extend(inputs)
model.ir_version = max(4, model.ir_version)
names = [x.name for x in inputs]
outputs = [x.name for x in model.graph.output]
assert len(names) == 1
onnx.save(model, "resnet50_normalized.onnx")
onnx.utils.extract_model("resnet50_normalized.onnx", "resnet50_prefix.onnx", names, [conv.input[0]])
onnx.utils.extract_model("resnet50_normalized.onnx", "resnet50_suffix.onnx", [conv.output[0]], outputs)
image = np.fromfile("resnet50.input.f32", dtype="<f4").reshape(1,3,224,224)
prefix = ort.InferenceSession("resnet50_prefix.onnx", providers=["CPUExecutionProvider"])
a = prefix.run(None, {names[0]: image})[0]
assert a.shape == (1,3,224,224)
si = max(float(np.max(np.abs(a)))/127, 1e-12)
sw = np.maximum(np.max(np.abs(w), axis=(1,2,3))/127, 1e-12)
aq = np.clip(np.rint(a/si),-127,127).astype(np.int8)
wq = np.clip(np.rint(w/sw[:,None,None,None]),-127,127).astype(np.int8)
padded = np.pad(aq[0], ((0,0),(3,3),(3,3)))
win = sliding_window_view(padded,(7,7),axis=(1,2))[:,::2,::2,:,:]
win = win.transpose(1,2,0,3,4).reshape(112*112,147)
expected = (wq.reshape(64,147).astype(np.int32) @ win.astype(np.int32).T).reshape(64,112,112)
aq.tofile("conv1_input.i8")
wq.tofile("conv1_weight.i8")
expected.astype("<i4").tofile("conv1_expected.i32")
(si*sw).astype("<f4").tofile("conv1_scale.f32")
sw.astype("<f4").tofile("conv1_weight_scale.f32")
print("Input:",aq.shape,"Weight:",wq.shape,"Output:",expected.shape)
print("PREPARATION PASS")
