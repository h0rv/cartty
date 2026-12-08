pico-8 cartridge // http://www.pico-8.com
version 42
__lua__
function checks()
 local p=0x8001
 for read in all({peek,peek2,peek4}) do
  if select('#',read(p))!=1 or select('#',read(p,0))!=0 then return false end
  if select('#',read(p,32767))!=32767 then return false end
 end

 poke2(p,1234,-0.5,-2.5)
 local a,b,c=peek2(p,3)
 if a!=1234 or b!=-1 or c!=-3 or peek2(p+4)!=-3 then return false end
 poke4(p,-12.5,0x0.0001)
 a,b=peek4(p,2)
 if a!=-12.5 or b!=0x0.0001 or peek4(p+4)!=b then return false end

 -- Copy enough bytes to distinguish both old limits (8192 and 8193).
 poke(p+8193,73)
 poke(0xa100,peek(p,8194))
 if peek(0xa100+8193)!=73 then return false end

 cartdata('cartty_numeric_api')
 dset(0,-3.5)
 dset(63,0x0.0001)
 for slot in all({64,256,-256,319}) do
  dset(slot,7)
  if dget(slot)!=0 then return false end
 end
 return dget(0)==-3.5 and dget(63)==0x0.0001 and peek4(0x5efc)==dget(63)
end

function _init()
 ok=checks()
 frame=0
end

function _draw()
 if ok then frame=1-frame end
 cls(frame)
end
