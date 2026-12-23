// Reference model of pkt_parser, called from tb.sv through DPI-C.
#include <stdint.h>
#include "svdpi.h"

enum { TRUNCATED = 1, VLAN = 2, IPV4 = 4, CSUM_OK = 8, L4 = 16, ETH = 32, FRAGMENT = 64 };
enum { MAX_LEN = 1 << 17 };

static uint64_t be(const uint8_t *p, int n) {
    uint64_t v = 0;
    for (int i = 0; i < n; i++) v = v << 8 | p[i];
    return v;
}

// Ones' complement sum of n bytes, folded to 16 bits.
static uint16_t ip_sum(const uint8_t *p, int n) {
    uint32_t sum = 0;
    for (int i = 0; i < n; i += 2) sum += (uint32_t)be(p + i, 2);
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)sum;
}

static unsigned parse(const uint8_t *p, int len, uint64_t *dst_mac, uint64_t *src_mac,
                      uint16_t *vlan_id, uint16_t *ethertype, uint8_t *proto, uint32_t *src_ip,
                      uint32_t *dst_ip, uint16_t *src_port, uint16_t *dst_port) {
    unsigned flags = 0;
    if (len >= 14 && be(p + 12, 2) == 0x8100) flags |= VLAN;
    int l3 = flags & VLAN ? 18 : 14;
    if (len < l3) return flags | TRUNCATED;

    flags |= ETH;
    *dst_mac = be(p, 6);
    *src_mac = be(p + 6, 6);
    *ethertype = (uint16_t)be(p + l3 - 2, 2);
    if (flags & VLAN) *vlan_id = be(p + 14, 2) & 0xfff;
    if (*ethertype != 0x0800) return flags;

    const uint8_t *ip = p + l3;
    if (len < l3 + 20) return flags | TRUNCATED;
    int hl = (ip[0] & 0xf) * 4;
    if (ip[0] >> 4 != 4 || hl < 20) return flags;  // malformed, not IPv4
    if (len < l3 + hl) return flags | TRUNCATED;

    flags |= IPV4;
    if (ip_sum(ip, hl) == 0xffff) flags |= CSUM_OK;
    *proto = ip[9];
    *src_ip = (uint32_t)be(ip + 12, 4);
    *dst_ip = (uint32_t)be(ip + 16, 4);
    if (be(ip + 6, 2) & 0x3fff) flags |= FRAGMENT;  // more fragments, or an offset
    int first_fragment = (be(ip + 6, 2) & 0x1fff) == 0;
    if (!first_fragment || (*proto != 6 && *proto != 17)) return flags;
    if (len < l3 + hl + 4) return flags | TRUNCATED;

    *src_port = (uint16_t)be(ip + hl, 2);
    *dst_port = (uint16_t)be(ip + hl + 2, 2);
    return flags | L4;
}

#ifdef __cplusplus
extern "C"  // Verilator compiles this file as C++
#endif
// Returns the flags above; fields the packet doesn't have read as 0.
void ref_parse(const svOpenArrayHandle pkt, int len, unsigned char *flags,
               unsigned long long *dst_mac, unsigned long long *src_mac, unsigned short *vlan_id,
               unsigned short *ethertype, unsigned char *proto, unsigned int *src_ip,
               unsigned int *dst_ip, unsigned short *src_port, unsigned short *dst_port) {
    uint64_t dm = 0, sm = 0;
    uint16_t vid = 0, et = 0, sp = 0, dp = 0;
    uint8_t pr = 0;
    uint32_t si = 0, di = 0;
    static uint8_t p[MAX_LEN];
    if (len > MAX_LEN) len = MAX_LEN;
    for (int i = 0; i < len; i++) p[i] = *(const uint8_t *)svGetArrElemPtr1(pkt, i);
    *flags = (unsigned char)parse(p, len, &dm, &sm, &vid, &et, &pr, &si, &di, &sp, &dp);
    *dst_mac = dm, *src_mac = sm, *vlan_id = vid, *ethertype = et, *proto = pr;
    *src_ip = si, *dst_ip = di, *src_port = sp, *dst_port = dp;
}
