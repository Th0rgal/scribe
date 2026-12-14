"""Minimal wlr-virtual-pointer v1 client for an isolated, initially empty Sway seat.

The deprecated swaymsg cursor commands alone don't reliably generate wl_pointer.frame.
"""
import socket
import struct
import time


def virtual_mouse(path):
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(3)
    sock.connect(str(path))

    def send(obj, opcode, payload):
        sock.sendall(struct.pack('=IHH', obj, opcode, len(payload) + 8) + payload)

    send(1, 1, struct.pack('=I', 2))  # wl_display.get_registry
    send(1, 0, struct.pack('=I', 3))  # wl_display.sync
    stream = sock.makefile('rb')
    interface = b'zwlr_virtual_pointer_manager_v1\0'
    while True:
        obj, opcode, size = struct.unpack('=IHH', stream.read(8))
        data = stream.read(size - 8)
        if obj == 3:
            raise RuntimeError('No wlr virtual pointer manager')
        if obj == 2 and opcode == 0 and data[8:].startswith(interface):
            name = struct.unpack_from('=I', data)[0]
            send(2, 0, struct.pack('=II', name, len(interface)) + interface.ljust(32, b'\0') + struct.pack('=II', 1, 4))
            send(4, 0, struct.pack('=II', 0, 5))  # create_virtual_pointer(null, id)
            break

    def input_event(opcode, *values):
        stamp = int(time.monotonic() * 1000) & 0xffffffff
        send(5, opcode, struct.pack('=I' + 'I' * len(values), stamp, *values))
        send(5, 4, b'')  # frame, also for motion (not implicit with swaymsg cursor set)

    return input_event
