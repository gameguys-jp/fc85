// SPDX-License-Identifier: MIT
// fc85pci: interface between the test driver and user programs. Shared by fc85pci.c (kernel) and fc85pci_test.c (user).
#pragma once

// {5B6B2B0E-0F0C-4B0B-9C57-8E3F5D1F0C85}
DEFINE_GUID(GUID_DEVINTERFACE_FC85PCI, 0x5b6b2b0e, 0x0f0c, 0x4b0b, 0x9c, 0x57, 0x8e, 0x3f, 0x5d, 0x1f, 0x0c, 0x85);

#define FC85PCI_MAX_BARS 3
#define FC85PCI_DMA_BYTES (4u * 1024 * 1024)

#define FC85PCI_CTL(n, m) CTL_CODE(FILE_DEVICE_UNKNOWN, 0x800 + (n), (m), FILE_READ_DATA | FILE_WRITE_DATA)
#define IOCTL_FC85PCI_INFO FC85PCI_CTL(0, METHOD_BUFFERED)      // out: FC85PCI_INFO
#define IOCTL_FC85PCI_READ32 FC85PCI_CTL(1, METHOD_BUFFERED)    // in: FC85PCI_REG, out: FC85PCI_REG
#define IOCTL_FC85PCI_WRITE32 FC85PCI_CTL(2, METHOD_BUFFERED)   // in: FC85PCI_REG
#define IOCTL_FC85PCI_READ_DMA FC85PCI_CTL(3, METHOD_OUT_DIRECT) // in: ULONG offset, out: bytes of the DMA buffer
#define IOCTL_FC85PCI_CLEAR_DMA FC85PCI_CTL(4, METHOD_BUFFERED) // in: ULONG fill byte

#define IOCTL_FC85PCI_CONFIG FC85PCI_CTL(5, METHOD_BUFFERED)    // out: the first 256 bytes of config space

// in: ULONG FC85PCI_STREAM_*, out: ULONG offset in the DMA buffer of the 1 MB block the FPGA writes. It stops when the
// handle is closed. Only for the fc85 design (hardware/fpga/common/pcie_app.v).
#define IOCTL_FC85PCI_STREAM FC85PCI_CTL(6, METHOD_BUFFERED)
#define FC85PCI_STREAM_OFF 0u
#define FC85PCI_STREAM_ON 1u
#define FC85PCI_STREAM_SWAP 2u                  // with ON: the other byte order for the data

// Registers of the fc85 design in BAR 0
#define FC85_REG_ID 0x00                        // FC85_ID, or its bytes reversed
#define FC85_REG_CTRL 0x08
#define FC85_REG_STATE 0x0C
#define FC85_REG_BASE_LO 0x10
#define FC85_REG_BASE_HI 0x14
#define FC85_ID 0x46433835u                     // "FC85"
#define FC85_BLOCK_BYTES 0x100000u

typedef struct _FC85PCI_INFO {
    ULONG Version;                          // 1
    ULONG BarCount;
    ULONGLONG BarBytes[FC85PCI_MAX_BARS];
    ULONGLONG DmaLogical;                   // address the FPGA uses to reach the DMA buffer
    ULONG DmaBytes;
    USHORT VendorId, DeviceId;
    USHORT LinkStatus;                      // PCIe Link Status: bits 3-0 speed, 9-4 width
    USHORT LinkCapsLow;                     // PCIe Link Capabilities, low half: bits 3-0 speed, 9-4 width
} FC85PCI_INFO;

typedef struct _FC85PCI_REG {
    ULONG Bar, Offset, Value;
} FC85PCI_REG;
