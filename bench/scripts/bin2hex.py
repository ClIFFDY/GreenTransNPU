#!/usr/bin/env python3
import sys

def main():
    src, dst = sys.argv[1], sys.argv[2]
    data = open(src, 'rb').read()
    # pad to 4-byte words
    while len(data) % 4:
        data += b'\x00'
    with open(dst, 'w') as f:
        for i in range(0, len(data), 4):
            w = int.from_bytes(data[i:i+4], 'little')
            f.write('%08x\n' % w)
    print('wrote %s: %d words (%d bytes)' % (dst, len(data)//4, len(data)))

if __name__ == '__main__':
    main()
