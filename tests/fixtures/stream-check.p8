pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function _init()
 printh("host message")
 if print("screen message",0,0,7)<=0 then bad_cursor() end
end
function _draw()
 if btn(4) then missing_after_input() end
end
