#ifndef RISCC_PLATFORM_H
#define RISCC_PLATFORM_H

#include <stdint.h>
#include <riscc/clock_config.h>

/* Shared minimal peripheral map for the current demo-board SoCs. */
#define RISCC_MMIO16(address) \
    (*(volatile uint16_t *)(uintptr_t)(address))
#define RISCC_MMIO32(address) \
    (*(volatile uint32_t *)(uintptr_t)(address))
/* Eight native-width slots at the top of the architectural address space. */
#if __RISCC_XLEN__ == 32
#define RISCC_MMIO_WORD RISCC_MMIO32
#define RISCC_DEVICE_BASE 0xffff0000u
#define RISCC_MMIO_SLOT(n) (0xffffffe0u + 4u * (n))
#else
#define RISCC_MMIO_WORD RISCC_MMIO16
#define RISCC_DEVICE_BASE 0u
#define RISCC_MMIO_SLOT(n) (0xfff0u + 2u * (n))
#endif
#define RISCC_UART_WORD RISCC_MMIO_WORD
#define RISCC_UART_DATA RISCC_MMIO_SLOT(0)
#define RISCC_UART_STATE RISCC_MMIO_SLOT(1)
#define RISCC_TIMER RISCC_MMIO_SLOT(2)
#define RISCC_IRQ_STATE RISCC_MMIO_SLOT(3)
#define RISCC_LED RISCC_MMIO_SLOT(4)
#ifndef RISCC_BOARD_DEMO
#define RISCC_TEST_IRQ RISCC_MMIO_SLOT(5)
#define RISCC_TEST_MARKER RISCC_MMIO_SLOT(6)
#define RISCC_TEST_RESULT RISCC_MMIO_SLOT(7)
#endif

/* Demo-board framebuffer. */
#ifdef RISCC_BOARD_DEMO
#define RISCC_SDRAM_BASE 0x10000000u
#define RISCC_FRAMEBUFFER_BASE RISCC_SDRAM_BASE
#define RISCC_PALETTE_BASE 0xfffff800u
#else
#define RISCC_FRAMEBUFFER_BASE 0x8000u
#endif
#if defined(RISCC_ICEPI_ZERO) || defined(RISCC_ATUM_A3) || defined(RISCC_DE23_LITE)
#define RISCC_FRAMEBUFFER_WIDTH 640u
#define RISCC_FRAMEBUFFER_HEIGHT 360u
#else
#define RISCC_FRAMEBUFFER_WIDTH 320u
#define RISCC_FRAMEBUFFER_HEIGHT 240u
#endif

#define RISCC_IRQ_PENDING RISCC_IRQ_STATE
#define RISCC_IRQ_ENABLE RISCC_IRQ_STATE
#define RISCC_IRQ_UART 0x0001u
#define RISCC_IRQ_TIMER 0x0002u


/* Write a non-zero delay to arm or rearm; read the free-running ticks. */
#define RISCC_TIMER_COUNT RISCC_TIMER
#define RISCC_TICKS RISCC_TIMER

static inline void riscc_timer_set_ticks(uint16_t delay_ticks)
{
    RISCC_MMIO_WORD(RISCC_TIMER_COUNT) = delay_ticks;
}

static inline uint16_t riscc_ticks(void)
{
    return (uint16_t)RISCC_MMIO_WORD(RISCC_TICKS);
}

/* Start the on-demand seconds service used by time().  Safe to call twice. */
#ifdef __cplusplus
extern "C"
{
#endif
void riscc_time_init(void);
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
/* Threaded demo BSP: one dedicated reader, after riscc_os_start(). */
uint8_t riscc_uart_read(void);
#endif
#ifdef __cplusplus
}
#endif

#define RISCC_UART_TX RISCC_UART_DATA
#define RISCC_UART_RX RISCC_UART_DATA
#define RISCC_UART_STATUS RISCC_UART_STATE
#define RISCC_UART_CTRL RISCC_UART_STATE
#define RISCC_UART_TX_READY 0x0001u
#define RISCC_UART_RX_READY 0x0002u
#define RISCC_UART_RX_OVERFLOW 0x0004u
#define RISCC_UART_IRQ_RX 0x0001u
#define RISCC_UART_IRQ_TX 0x0002u

#endif
