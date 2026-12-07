-- Source for pulse.tic: bank 0 DEFAULT chunk followed by this CODE chunk.
local t=0
function TIC()
 cls(1)
 rect(t,64,8,8,10)
 if t%8==0 then sfx(0,'C-4',8,0,8) end
 t=(t+1)%232
end
