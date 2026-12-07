pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
-- cartty player-one input check
function _init()
 poke(0x5f2d,1)
end

function _draw()
 cls(1)
 print("player one",4,4,7)
 local labels={"left","right","up","down","o","x"}
 for i=0,5 do
  local y=16+i*9
  rectfill(4,y,8,y+4,btn(i) and 11 or 5)
  print(labels[i+1],12,y,7)
 end
 local x,y,b=stat(32),stat(33),stat(34)
 print("mouse "..x..","..y,4,82,7)
 print("buttons "..b,4,92,7)
 line(x-2,y,x+2,y,10)
 line(x,y-2,x,y+2,10)
end
