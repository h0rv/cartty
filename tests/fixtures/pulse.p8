pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
local t=0
function _init()
 -- sfx 0: one triangle note, volume 4, speed 16
 poke(0x3200,24)
 poke(0x3201,8)
 poke(0x3241,16)
end
function _update60()
 if t%8==0 then sfx(0,0,0,1) end
 t=(t+1)%120
end
function _draw()
 cls(1)
 rectfill(t,60,t+7,67,10)
end
