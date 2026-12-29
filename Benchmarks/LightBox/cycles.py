"""Independent Cycles reference. Only the comparison uses Blender and NumPy."""
import bpy
import json
import math
import os
import numpy as np
from pathlib import Path
import sys
import time
from mathutils import Vector

args = sys.argv[sys.argv.index("--") + 1:]
out = Path(args[0]).resolve()
out.mkdir(parents=True,exist_ok=True)
room = json.loads(Path(__file__).with_name("room.json").read_text())
size = room["size"]
variant = os.getenv("LIGHTBENCH_VARIANT","diffuse")
sphere = room["sphere"]
sky = room["sky"]
outdoor = variant == "outdoor"
orb = variant in ("metal","glass")
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.render.resolution_x = scene.render.resolution_y = size
scene.render.resolution_percentage = 100
scene.render.use_persistent_data = True
scene.render.image_settings.file_format = "OPEN_EXR"
scene.render.image_settings.color_depth = "32"
scene.render.image_settings.exr_codec = "NONE"
scene.render.film_transparent = False
scene.render.dither_intensity = 0
scene.world = bpy.data.worlds.new("Black")
scene.world.color = (0,0,0)
# In Blender 5, setting World.color alone leaves a non-black Background node.
for node in scene.world.node_tree.nodes:
    if node.type == "BACKGROUND":
        node.inputs["Color"].default_value = (0.0,0.0,0.0,1.0)
        node.inputs["Strength"].default_value = 0.0
        if outdoor:
            node.inputs["Color"].default_value = (*sky["color"],1.0)
            node.inputs["Strength"].default_value = 1.0
cycles = scene.cycles
cycles.use_denoising = False
cycles.use_adaptive_sampling = False
cycles.pixel_filter_type = "BOX"
cycles.max_bounces = cycles.diffuse_bounces = room["depth"]-1
cycles.min_light_bounces = room["depth"]-1
cycles.glossy_bounces = cycles.transmission_bounces = room["depth"]-1
cycles.blur_glossy = 0.0
cycles.sample_clamp_direct = cycles.sample_clamp_indirect = 0
cycles.light_sampling_threshold = 0
prefs = bpy.context.preferences.addons["cycles"].preferences
prefs.compute_device_type = 'METAL'
prefs.refresh_devices()
for dev in prefs.devices:
    dev.use = dev.type == 'METAL'
assert any(d.use for d in prefs.devices), "Metal backend unavailable"
cycles.device = "GPU"
print("CYCLES DEVICES", [(d.type,d.name) for d in prefs.devices if d.use], flush=True)

def position(v):
    return Vector((v[0],-v[2],v[1]))

data = bpy.data.cameras.new("Pinhole")
camera = bpy.data.objects.new("Camera",data)
scene.collection.objects.link(camera)
scene.camera = camera
data.sensor_fit = 'VERTICAL'
data.sensor_height = 24
data.lens = 12 / math.tan(math.radians(room["fov"])/2)
camera.location = position(room["eye"])
camera.rotation_euler = (position(room["target"])-camera.location).to_track_quat('-Z','Y').to_euler()

def material(color,emitter=False):
    m = bpy.data.materials.new("Diffuse")
    if bpy.app.version < (5,0,0):
        m.use_nodes = True
    m.node_tree.nodes.clear()
    output = m.node_tree.nodes.new('ShaderNodeOutputMaterial')
    shader = m.node_tree.nodes.new('ShaderNodeEmission' if emitter else 'ShaderNodeBsdfDiffuse')
    shader.inputs[0].default_value = (*color,1)
    if not emitter:
        shader.inputs['Roughness'].default_value = 0.0
    m.node_tree.links.new(shader.outputs[0],output.inputs['Surface'])
    return m

for idx, box in enumerate(room["boxes"]):
    if outdoor and 1 <= idx <= 4: continue
    if orb and idx == len(room["boxes"])-1: continue
    bpy.ops.mesh.primitive_cube_add(size=1,location=position(box["p"]))
    obj = bpy.context.object
    x,y,z = box["size"]
    obj.scale = (100,100,0.1) if outdoor and idx==0 else (x,z,y)
    obj.rotation_euler.z = box["angle"]
    obj.data.materials.append(material(box["rgb"]))

if orb:
    radius = sphere["radius"]
    rows, cols = sphere["rings"],sphere["segments"]
    points, normals, faces = [], [], []
    for j in range(rows+1):
        v = math.pi*j/rows
        for i in range(cols+1):
            a = math.tau*i/cols
            n = position((math.sin(a)*math.sin(v),math.cos(v),math.cos(a)*math.sin(v)))
            normals.append(n)
            points.append(n*radius)
            u = j*(cols+1)+i
            w = u+cols+1
            if j<rows and i<cols:
                if j>0: faces.append((u,w,u+1))
                if j+1<rows: faces.append((u+1,w,w+1))
    mesh = bpy.data.meshes.new("Sphere")
    mesh.from_pydata(points,[],faces)
    mesh.update()
    for poly in mesh.polygons:
        poly.use_smooth = True
    mesh.normals_split_custom_set_from_vertices(normals)
    obj = bpy.data.objects.new("Sphere",mesh)
    obj.location = position(sphere["center"])
    scene.collection.objects.link(obj)
    mat = material([1,1,1])
    shader = mat.node_tree.nodes.new("ShaderNodeBsdfGlass" if variant=="glass" else "ShaderNodeBsdfAnisotropic")
    shader.distribution = "GGX"
    shader.inputs["Color"].default_value = (1,1,1,1)
    shader.inputs["Roughness"].default_value = sphere["roughness"] if variant=="metal" else 0
    if variant=="glass": shader.inputs["IOR"].default_value = sphere["ior"]
    dest = next(n for n in mat.node_tree.nodes if n.type=="OUTPUT_MATERIAL")
    mat.node_tree.links.new(shader.outputs[0],dest.inputs["Surface"])
    mesh.materials.append(mat)

if outdoor:
    a,e = math.radians(sky["azimuth"]),math.radians(sky["elevation"])
    direction = position((math.sin(a)*math.cos(e),math.sin(e),math.cos(a)*math.cos(e)))
    bpy.ops.object.light_add(type="SUN")
    light = bpy.context.object
    light.rotation_euler = (-direction).to_track_quat('-Z','Y').to_euler()
    light.data.energy = math.pi*(1.42+0.45*(1-math.sin(e)))*sky["intensity"]
    light.data.color = (1.0,0.965,0.885)
    light.data.angle = math.radians(sky["angularRadius"])*2
else:
    panel = room["panel"]
    bpy.ops.mesh.primitive_plane_add(size=1,location=position(panel["center"]))
    light = bpy.context.object
    light.rotation_euler.x = math.pi
    light.scale = (panel["width"],panel["length"],1)
    light.data.materials.append(material(panel["radiance"],True))
print("CYCLES",bpy.app.version_string,"depth",cycles.max_bounces,"filter",cycles.pixel_filter_type,flush=True)

# The warm wall time excludes export and the first render.
for index, spp in enumerate([1] + [int(arg) for arg in args[1:]]):
    cycles.samples = spp
    cycles.seed = int(os.getenv("LIGHTBENCH_SEED","704" if spp >= 1024 else "37"))
    scene.render.filepath = str(out / "film.exr")
    start = time.perf_counter()
    bpy.ops.render.render(write_still=False)
    elapsed = time.perf_counter()-start
    bpy.data.images["Render Result"].save_render(scene.render.filepath, scene=scene)
    img = bpy.data.images.load(scene.render.filepath,check_existing=False)
    raw = np.empty(size*size*4,dtype=np.float32)
    img.pixels.foreach_get(raw)
    rgb = raw.reshape(size,size,4)[:,:,:3]
    if index > 0:
        with (out / ("cycles-%d.pfm"%spp)).open("wb") as f:
            f.write(("PF\n%d %d\n-1.0\n"%(size,size)).encode())
            rgb.astype("<f4").tofile(f)
        print("CYCLES_FRAME",spp,"wall_s",round(elapsed,6),"mean",rgb.mean(axis=(0,1)),flush=True)
    bpy.data.images.remove(img)
(out / "film.exr").unlink(missing_ok=True)
