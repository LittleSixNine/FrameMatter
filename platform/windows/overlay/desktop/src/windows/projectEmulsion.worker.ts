import fragment from './projectEmulsion.frag?raw';

// Match ProjectHomeArtwork. The noise samples belong to this grid, not to the
// screen. Recomputing at the client size would change the grain on every resize.
const width = 5120, height = 2560;
const vertex = `#version 300 es
void main() {
  vec2 p = vec2(gl_VertexID == 1 ? 3.0 : -1.0, gl_VertexID == 2 ? 3.0 : -1.0);
  gl_Position = vec4(p, 0.0, 1.0);
}`;

function render(): ImageBitmap {
  const surface = new OffscreenCanvas(width, height);
  const gl = surface.getContext('webgl2', { alpha:false, antialias:false, depth:false });
  if (!gl || gl.drawingBufferWidth !== width || gl.drawingBufferHeight !== height) {
    throw Error('Full-size WebGL2 canvas unavailable');
  }
  const program = gl.createProgram()!;
  for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]] as const) {
    const shader = gl.createShader(type)!;
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    const errors = gl.getAttachedShaders(program)?.map(s => gl.getShaderInfoLog(s)).join(' ');
    throw Error(errors || gl.getProgramInfoLog(program) || 'Emulsion shader failed');
  }
  gl.useProgram(program);
  gl.disable(gl.DITHER);
  gl.uniform2f(gl.getUniformLocation(program, 'size'), width, height);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
  if (gl.isContextLost() || gl.getError() !== gl.NO_ERROR) throw Error('Emulsion draw failed');
  return surface.transferToImageBitmap();
}

const port = self as unknown as Worker;
try {
  const image = render();
  port.postMessage(image, [image]);
} catch (error) {
  port.postMessage(String(error));
}
