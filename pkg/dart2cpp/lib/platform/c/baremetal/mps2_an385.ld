/* QEMU mps2-an385（Cortex-M3）：0x00000000 起 4MB 当作 Flash，0x20000000 起 4MB RAM。
 * 栈在 RAM 顶部，其余 RAM 在 .bss 之后全部给堆。 */
MEMORY
{
  FLASH (rx)  : ORIGIN = 0x00000000, LENGTH = 4M
  RAM   (rwx) : ORIGIN = 0x20000000, LENGTH = 4M
}

ENTRY(Reset_Handler)

STACK_SIZE = DEFINED(STACK_SIZE) ? STACK_SIZE : 256K;

SECTIONS
{
  .text :
  {
    KEEP(*(.isr_vector))
    *(.text*)
    *(.rodata*)
    . = ALIGN(4);
  } > FLASH

  .ARM.extab : { *(.ARM.extab* .gnu.linkonce.armextab.*) } > FLASH
  .ARM.exidx :
  {
    __exidx_start = .;
    *(.ARM.exidx* .gnu.linkonce.armexidx.*)
    __exidx_end = .;
  } > FLASH

  .data :
  {
    __data_start__ = .;
    *(.data*)
    . = ALIGN(4);
    __data_end__ = .;
  } > RAM AT > FLASH
  __data_load__ = LOADADDR(.data);

  .bss (NOLOAD) :
  {
    __bss_start__ = .;
    *(.bss*)
    *(COMMON)
    . = ALIGN(8);
    __bss_end__ = .;
  } > RAM

  __heap_start__ = .;
  end = .;
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
  __heap_end__ = __stack_top - STACK_SIZE;
  ASSERT(__heap_end__ > __heap_start__, "RAM too small for .bss + stack")
}
