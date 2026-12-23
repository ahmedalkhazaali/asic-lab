// Reference model of the routing decision in SPEC.md, from the packet's bytes. Called through DPI-C.
#include <string.h>
#include "../pkt_parser/ref_model.c"

// CRC-32 (IEEE 802.3), one bit at a time.
static uint32_t crc32(const uint8_t *p, int n) {
    uint32_t crc = 0xffffffff;
    for (int i = 0; i < 8 * n; i++) {
        uint32_t bit = (p[i / 8] >> i % 8 & 1) ^ (crc & 1);
        crc = crc >> 1 ^ (bit ? 0xedb88320 : 0);
    }
    return ~crc;
}

#ifdef __cplusplus
extern "C"
#endif
// Returns the parser model's flags; out is the output port, or -1 for a bad packet.
int route(const svOpenArrayHandle pkt, int len, int outputs, int *out) {
    static uint8_t p[MAX_LEN];
    uint64_t dst_mac, src_mac;
    uint16_t vlan_id, ethertype = 0, src_port, dst_port;
    uint32_t src_ip, dst_ip;
    uint8_t proto;
    uint8_t key[13] = {0};

    if (len > MAX_LEN) len = MAX_LEN;
    for (int i = 0; i < len; i++) p[i] = *(const uint8_t *)svGetArrElemPtr1(pkt, i);
    int flags = (int)parse(p, len, &dst_mac, &src_mac, &vlan_id, &ethertype, &proto, &src_ip, &dst_ip,
                           &src_port, &dst_port);
    *out = -1;
    if (flags & TRUNCATED) return flags;
    if (ethertype == 0x0800 && (!(flags & IPV4) || !(flags & CSUM_OK))) return flags;

    const uint8_t *ip = p + (flags & VLAN ? 18 : 14);
    if (flags & IPV4) {
        memcpy(key, ip + 12, 8);
        key[8] = proto;
        if (flags & L4 && !(flags & FRAGMENT)) memcpy(key + 9, ip + 4 * (ip[0] & 0xf), 4);
    } else {
        memcpy(key, p + 6, 6);
        memcpy(key + 6, p, 6);
    }
    *out = (int)((uint64_t)(crc32(key, 13) >> 16) * (uint64_t)outputs >> 16);
    return flags;
}
