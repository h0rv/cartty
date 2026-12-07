pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
-- moon mail: an original cartty demo
-- SPDX-License-Identifier: CC0-1.0
local t=0
local moon_radius=16
local ship={
 "....77..........",
 "....cc77........",
 "..777777777.....",
 ".777777cc1177...",
 "8555877cc117777.",
 "8855588777777777",
 "..558888888888..",
 "....cceee.......",
 "...ccc.........."
}

function _update60()
 t=(t+1)%128
end

function _draw()
 cls(1)
 for i=0,42 do
  local x=(i*43-flr(t/2))%64
  local y=(i*i*7+i*5)%82
  pset(x,y,6) pset(x+64,y,6)
 end
 -- the far moon and its craters
 circfill(91,34,moon_radius,15)
 circfill(86,30,3,14)
 circfill(96,39,2,14)
 circfill(94,24,1,14)
 -- two ridgelines move at different speeds
 for x=0,127 do
  local a=(x+flr(t/2))%64
  local b=(x+t)%32
  local h=96-abs(a-32)*0.6
  line(x,h,x,127,13)
  line(x,106-abs(b-16)*0.7,x,127,2)
 end
 local y=53+flr(5*sin(t/128))
 local x=23
 circfill(x-3,y+10,3+t%2,9)
 line(x-8-t%3,y+10,x,y+10,10)
 for j=1,#ship do
  for i=1,#ship[j] do
   local c=sub(ship[j],i,i)
   if c!="." then
    local u,v=x+2*i-2,y+2*j-2
    rectfill(u,v,u+1,v+1,tonum("0x"..c))
   end
  end
 end
end
