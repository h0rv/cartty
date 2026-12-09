pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function _init()
 poke(0x5f2d,1)
 printh("boot-one")
end
function _update()
 if btnp(4) then printh("key-ok") end
 if stat(34)==1 and not clicked then
  printh("mouse:"..stat(32)..","..stat(33))
  clicked=true
 end
 if btnp(5) then missing_after_input() end
end
function _draw()
 cls(12)
end
