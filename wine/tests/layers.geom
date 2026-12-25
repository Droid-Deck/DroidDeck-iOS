#version 450
layout(triangles) in;
layout(triangle_strip, max_vertices = 6) out;
layout(location = 0) out vec4 color;
void main() {
    for (int layer = 0; layer < 2; layer++) {
        for (int i = 0; i < 3; i++) {
            gl_Layer = layer;
            color = layer == 0 ? vec4(0, 0, 1, 1) : vec4(0, 1, 0, 1);
            gl_Position = gl_in[i].gl_Position;
            EmitVertex();
        }
        EndPrimitive();
    }
}
