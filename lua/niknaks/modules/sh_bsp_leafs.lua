-- Copyright © 2022-2072, Nak, https://steamcommunity.com/id/Nak2/
-- All Rights Reserved. Not allowed to be reuploaded.
-- License: https://github.com/Nak2/NikNaks/blob/main/LICENSE

local obj_tostring = "BSP %s [ %s ]"
local format, clamp, min, max = string.format, math.Clamp, math.min, math.max

--- @class BSPObject
--- @field _dispFaceLeaf table<number, BSPFaceObject[]> Leaf index -> list of displacement faces touching it.
local meta = NikNaks.__metatables["BSP"]

--- @class BSPLeafObject
-- PVS/PAS and trace modules extend this metatable. Retain those methods on refresh.
local meta_leaf = NikNaks.__metatables["BSP Leaf"] or {}
meta_leaf.__index = meta_leaf
meta_leaf.__tostring = function( self ) return ( format( obj_tostring, "Leaf", self.__id ) ) end
meta_leaf.MetaName = "BSP Leaf"
NikNaks.__metatables["BSP Leaf"] = meta_leaf

local MAX_MAP_NODES = 65536
local TEST_EPSILON = 0.01
local FLT_EPSILON = 1.192092896e-07
local canGenerateParents = false

---Returns face index -> visibility clusters from the BSP's leaf-face links.
---False means a face touches a non-solid leaf with no valid cluster; absent faces have no links.
---The BSP owns the cached table. Brush-model transforms are not applied.
---@param pause function? # Optional cooperative yield, called every 256 leaves.
---@return table<number, number[]|false>
function meta:GetFaceClusters( pause )
	if self._faceClusters then return self._faceClusters end
	local result, count = {}, 0
	local leafFaces = self:GetLeafFaces()
	for _, leaf in pairs( self:GetLeafs() ) do
		local cluster = leaf.cluster
		for index = leaf.firstleafface + 1, leaf.firstleafface + leaf.numleaffaces do
			local face = leafFaces[index]
			if face then
				local clusters = result[face]
				if cluster < 0 and bit.band( leaf.contents or 0, CONTENTS_SOLID ) == 0 then
					result[face] = false
				elseif cluster >= 0 and clusters ~= false then
					if not clusters then result[face] = { cluster }
					else
						local found = false
						for i = 1, #clusters do if clusters[i] == cluster then found = true break end end
						if not found then clusters[#clusters + 1] = cluster end
					end
				end
			end
		end
		count = count + 1
		if pause and count % 256 == 0 then pause() end
	end
	self._faceClusters = result
	return result
end

--- Generates parentNodes for nodes and leafs.
--- @param self BSPObject
--- @param nodeNum integer
--- @param parent integer
--- @param nodes MapNode[]
--- @param leafs BSPLeafObject[]
local function makeParents(self, nodeNum, parent, nodes, leafs, firstRun)
	if firstRun and not canGenerateParents then return end
	canGenerateParents = false

	nodes[nodeNum].parentNode = parent

	for i = 1, 2 do
		local j = nodes[nodeNum].children[i]
		if j < 0 then
			leafs[-j - 1].parentNode = nodeNum;
		else
			makeParents(self, j, nodeNum, nodes, leafs)
		end
	end
end

--- Returns a table of map nodes
--- @return MapNode[]
function meta:GetNodes()
	if self._node then return self._node end
	self._node = {}
	local data = self:GetLump( 5 )
	local nodes = self._node
	local planes = self:GetPlanes()

	for i = 0, math.min( data:Size() / 256, MAX_MAP_NODES ) - 1 do
		--- @class MapNode
		--- @field children number[]
		--- @field planenum number
		--- @field plane BSPPlane
		--- @field mins Vector
		--- @field maxs Vector
		--- @field firstFace number
		--- @field numFaces number
		--- @field area number
		--- @field padding number
		--- @field parentNode number

		local planenum = data:ReadLong()
		nodes[i] = {
			planenum = planenum,
			plane = planes[ planenum ],
			children = { data:ReadLong(), ( data:ReadLong() ) },
			mins = Vector( data:ReadShort(), data:ReadShort(), data:ReadShort() ),
			maxs = Vector( data:ReadShort(), data:ReadShort(), data:ReadShort() ),
			firstFace = data:ReadUShort(),
			numFaces = data:ReadUShort(),
			area = data:ReadShort(),
			padding = data:ReadShort(),
			parentNode = -1,
		}
	end

	self:ClearLump( 5 )

	canGenerateParents = true
	makeParents(self, 0, -1, self._node, self:GetLeafs(), true)
	canGenerateParents = false
	return self._node
end

--- Returns a table of map leafs.
--- @return BSPLeafObject[], number num_clusters
function meta:GetLeafs()
	if self._leafs then return self._leafs, self._leafs_num_clusters end

	--- @type BSPLeafObject[]
	self._leafs = {}

	local lumpversion = self:GetLumpVersion( 10 )
	local data = self:GetLump( 10 )
	local leafs = self._leafs
	local band, rshift = bit.band, bit.rshift
	local size = 240  -- version

	if lumpversion == 0 then
		size = size + 192 -- byte r, byte g,  byte b +  char expo
	end

	size = size + 16

	-- Some old maps (BSP v18, e.g. c4a1y) say "lump version 0" but only hold 32 byte leafs. When the size the
	-- version implies does not divide the lump evenly and the other one does, trust the lump size instead.
	local bits = data:Size()
	if size == 448 and bits % 448 ~= 0 and bits % 256 == 0 then size = 256
	elseif size == 256 and bits % 256 ~= 0 and bits % 448 == 0 then size = 448 end

	local n = 0
	for i = 0, data:Size() / size - 1 do
		data:Seek( i * size )

		--- @class BSPLeafObject
		--- @field mins Vector
		--- @field maxs Vector
		local contents = data:ReadLong() 	-- 32	32	4
		local cluster = data:ReadShort() 	-- 16	48	6
		if cluster + 1 > n then n = cluster + 1 end
		local d = data:ReadUShort()

		local t = setmetatable( {
			contents = contents,
			cluster = cluster,
			area = band( d, 0x1FF ),		-- 16	64	8
			flags = rshift( d, 9 ),			-- 16	80	10
			mins = Vector( data:ReadShort(), data:ReadShort(), data:ReadShort() ), -- 16 x 3 ( 48 )	128		16
			maxs = Vector( data:ReadShort(), data:ReadShort(), data:ReadShort() ), -- 16 x 3 ( 48 )	176		22
			firstleafface 	= data:ReadUShort(),	-- 16	192		24
			numleaffaces 	= data:ReadUShort(),	-- 16	208		26
			firstleafbrush 	= data:ReadUShort(),	-- 16	224		28
			numleafbrushes 	= data:ReadUShort(),	-- 16	240		30
			leafWaterDataID = data:ReadShort(),	-- 16	256		32
			__id = i,
			__map = self,
			parentNode = -1,
		}, meta_leaf )

		if t.leafWaterDataID > -1 then
			t.leafWaterData = self:GetLeafWaterData()[t.leafWaterDataID]
		end

		leafs[i] = t
	end

	self._leafs_num_clusters = n
	self:ClearLump( 10 )

	canGenerateParents = true
	makeParents(self, 0, -1, self:GetNodes(), self._leafs, true)
	canGenerateParents = false

	return self._leafs, n
end

--- Returns a list of LeafWaterData. Holds the data of leaf nodes that are inside water.
--- @return BSPLeafWaterData[]
function meta:GetLeafWaterData()
	if self._pLeafWaterData then return self._pLeafWaterData end

	local data = self:GetLump( 36 )
	self._pLeafWaterData = {}

	-- dleafwaterdata_t is 12 bytes: two floats, one short and two
	-- padding bytes. BitBuffer sizes and Skip offsets are in bits.
	for i = 0, math.floor( data:Size() / 96 ) - 1 do
		--- @class BSPLeafWaterData
		--- @field surfaceZ number The height of the water surface
		--- @field minZ number The minimum height of the water
		--- @field surfaceTexInfoID number The texture info ID
		--- @field texture string? The texture name of the water
		--- @field material IMaterial? The material of the water
		local t = {}
		t.surfaceZ = data:ReadFloat()
		t.minZ = data:ReadFloat()
		t.surfaceTexInfoID = data:ReadShort()
		local texInfo = self:GetTexInfo()[ t.surfaceTexInfoID ]
		if(texInfo ~= nil)then
			local texString = self:GetTexdataStringData()[ texInfo.texdata ]
			t.texture = texString
			t.material = Material( texString )
		end
		data:Skip( 16 ) -- structure padding, not another water record
		self._pLeafWaterData[i] = t
	end

	self:ClearLump( 36 )
	return self._pLeafWaterData
end

--- Returns the leaf minimum distance-to-water table (lump 46).
--- One unsigned short per leaf (0-indexed); 0 means the leaf is underwater.
--- @return number[]
function meta:GetLeafMinDistToWater()
	if self._leafMinDistToWater then return self._leafMinDistToWater end

	local data = self:GetLump( 46 )
	self._leafMinDistToWater = {}

	for i = 0, data:Size() / 16 - 1 do
		self._leafMinDistToWater[i] = data:ReadUShort()
	end

	self:ClearLump( 46 )
	return self._leafMinDistToWater
end

--- Returns the number of leaf-clusters
--- @return number
function meta:GetLeafsNumClusters()
	local _, num_clusters = self:GetLeafs()
	return num_clusters
end

--- Returns the brushes in the given leaf.
--- @return BSPBrushObject[]
function meta_leaf:GetBrushes()
	if self._brushes then return self._brushes end

	--- @type BSPBrushObject[]
	self._brushes = {}
	local brush = self.__map:GetBrushes()
	local leafBrushes = self.__map:GetLeafBrushes()
	local c = self.firstleafbrush
	for i = 0, self.numleafbrushes - 1 do
		local f_id = leafBrushes[ i + c + 1 ]
		self._brushes[i + 1] = f_id
	end

	return self._brushes
end

local mat = Material( "vgui/menu_mode_border" )
local defaultColor = Color( 255, 0, 0, 255 )

--- A simple debug-render function that renders the leaf
--- @CLIENT
--- @param col Color
function meta_leaf:DebugRender( col )
	render.SetMaterial( mat )
	render.SetBlend( 0.8 )
	render.DrawBox( Vector( 0, 0, 0 ), Angle( 0, 0, 0 ), self.maxs, self.mins, col or defaultColor )
	render.SetBlend( 1 )
end

--- Returns the leaf index.
--- @return number
function meta_leaf:GetIndex()
	return self.__id or -1
end

--- Returns the leaf area.
--- @return number
function meta_leaf:GetArea()
	return self.area or -1
end

---In most cases, leafs within the skybox share the same value and are have the cluster id of 0.
-- However older Source versions doesn't have 3D skyboxes and untested on maps without 3D skybox.
--function meta_leaf:In3DSkyBox()
--	return self.cluster == 0
--end

--- Returns true if the leaf has the 3D sky within its PVS.
--- Note: Seems to be broken from EP2 and up.
--- @return boolean
function meta_leaf:HasSkyboxInPVS()
	return bit.band( self.flags, 0x1 ) ~= 0
end

--- Returns true if the leaf has the 3D sky within its PVS.
--- Note: Seems to be deprecated. Use Leaf:HasSkyboxInPVS() and BSP:HasSkyBox() instead.
--- @return boolean
--- @deprecated
function meta_leaf:Has2DSkyboxInPVS()
	return bit.band( self.flags, 0x4 ) ~= 0
end

--- Returns true if the leaf contains said content
--- @param CONTENTS CONTENTS
--- @return boolean
function meta_leaf:HasContents( CONTENTS )
	if CONTENTS == 0 then return self.contents == CONTENTS end
	return bit.band( self.contents, CONTENTS ) ~= 0
end

--- Returns the content flag the leaf has.
--- @return CONTENTS
function meta_leaf:GetContents()
	return self.contents
end

--- Returns a list of faces within this leaf. Starting at 1.
--- Note: A face can be in multiple leafs.
--- @param includeDisplacment boolean? # If true, it will include displacment faces. Note: this can be slow.
--- @return BSPFaceObject[]
function meta_leaf:GetFaces(includeDisplacment)
	if includeDisplacment then
		if self._faces_disp then return self._faces_disp end
	else
		if self._faces then return self._faces end
	end

	-- Build base face list if not already done
	if not self._faces then
		--- @type BSPFaceObject[]
		self._faces = {}
		local faces = self.__map:GetFaces()
		local leafFace = self.__map:GetLeafFaces()
		local c = self.firstleafface

		for i = 0, self.numleaffaces - 1 do
			local f_id = leafFace[ i + c + 1 ]
			self._faces[i + 1] = faces[f_id]
		end
	end

	if not includeDisplacment then
		return self._faces
	end

	-- Build displacement-inclusive list
	--- Displacments aren't included in leafs, we need to manually add them.
	if(not self.__map._dispFaceLeaf) then
		--- @type table<number, BSPFaceObject[]>
		self.__map._dispFaceLeaf = {}
		for key, value in pairs(self.__map:GetDisplacmentFaces()) do
			local vertexs = value:GetVertexs()
			if vertexs == nil or #vertexs ~= 4 then continue end -- Invalid displacment
			local leafs = self.__map:AABBInLeafs(0, vertexs[1], vertexs[3])
			for key, leaf in pairs(leafs) do
				if(not self.__map._dispFaceLeaf[leaf:GetIndex()]) then
					self.__map._dispFaceLeaf[leaf:GetIndex()] = {}
				end
				table.insert(self.__map._dispFaceLeaf[leaf:GetIndex()], value)
			end
		end
	end

	-- Copy base faces then append displacement faces into the disp cache
	local t = {}
	for i = 1, #self._faces do t[i] = self._faces[i] end
	local dispFaces = self.__map._dispFaceLeaf[self:GetIndex()]
	if dispFaces then
		for _, value in pairs(dispFaces) do
			t[#t + 1] = value
		end
	end
	self._faces_disp = t
	return self._faces_disp
end

--- Returns true if the leaf has water within.
--- @return boolean
function meta_leaf:HasWater()
	return self.leafWaterDataID > -1
end

--- Returns the water data, if any.
--- @return table?
function meta_leaf:GetWaterData()
	return self.leafWaterData
end

--- Returns the water MaxZ within the leaf.
--- @return number?
function meta_leaf:GetWaterMaxZ()
	return self.leafWaterData and self.leafWaterData.surfaceZ
end

--- Returns the minimum distance from this leaf to any water surface (lump 46).
--- Returns 0 if the leaf is underwater. Returns nil if lump data is unavailable.
--- @return number?
function meta_leaf:GetMinDistToWater()
	local t = self.__map:GetLeafMinDistToWater()
	return t[self.__id]
end

--- Returns the water MinZ within the leaf.
--- @return number?
function meta_leaf:GetWaterMinZ()
	return self.leafWaterData and self.leafWaterData.minZ
end

--- Returns true if the leaf is outside the map.
--- @return boolean
function meta_leaf:IsOutsideMap()
	-- Locations outside the map are always cluster -1. However we check to see if the contnets is solid to be sure.
	return self.cluster == -1 and self.contents == 1
end

--- Returns the cluster-number for the leaf. Cluster numbers can be shared between multiple leafs. Note, SkyBox leafs the same cluster number.
--- @return number cluster # The cluster number of the leaf.
function meta_leaf:GetCluster()
	return self.cluster
end

--- Returns true if the position is within the given leaf. Do note leafs in older maps, sometimes overlap.
--- @param position Vector
--- @return boolean
function meta_leaf:IsPositionWithin( position )
	local l = self.__map:PointInLeaf(0, position)
	if not l then return false end
	return l:GetIndex() == self:GetIndex()
end

--- Returns a list of all leafs around the given leaf. Do note this is a rough estimate and may not be 100% accurate. Leafs are not always perfect cubes.
--- @param borderSize number? @The size of the border around the leaf.
--- @return BSPLeafObject[]
function meta_leaf:GetAdjacentLeafs(borderSize)
	local t, i, s = {}, 1, borderSize or 2
	for _, leaf in ipairs( self.__map:AABBInLeafs(0, self.mins, self.maxs, s) ) do
		if leaf == self then continue end
		t[i] = leaf
		i = i + 1
	end
	return t
end

--- Returns true if the leafs are adjacent to each other. Do note this is a rough estimate and may not be 100% accurate. Leafs are not always perfect cubes.
--- @return boolean
function meta_leaf:IsLeafAdjacent( leaf )
	for _, c_leaf in ipairs( self:GetAdjacentLeafs() ) do
		if c_leaf == leaf then return true end
	end
	return false
end

--- Roughly returns the distance from leaf to the given position.
--- @param position Vector
--- @return number
function meta_leaf:Distance( position )
	local cPos = Vector(clamp(position.x, self.mins.x, self.maxs.x),
						clamp(position.y, self.mins.y, self.maxs.y),
						clamp(position.z, self.mins.z, self.maxs.z))
	return cPos:Distance( position )
end

--- Roughly returns the distance from leaf to the given position.
--- @param position Vector
--- @return number
function meta_leaf:DistToSqr( position )
	local cPos = Vector(clamp(position.x, self.mins.x, self.maxs.x),
						clamp(position.y, self.mins.y, self.maxs.y),
						clamp(position.z, self.mins.z, self.maxs.z))
	return cPos:DistToSqr( position )
end

local planeMeta = NikNaks.__metatables["BSP Plane"]

--- Returns a list of planes, pointing into the leaf.
--- @return BSPPlane[]
function meta_leaf:GetBoundaryPlanes()
	local nodeIndex = self.parentNode
	local list = {}
	if not nodeIndex then return list end

	local child = -( self:GetIndex() + 1 )
	local nodes = self.__map:GetNodes()
	while ( nodeIndex >= 0 ) do
		local node = nodes[nodeIndex]
		local plane = node.plane
		if( node.children[1] == child ) then
			list[#list + 1] = plane
		else
			list[#list + 1] = setmetatable({
				dist = -plane.dist,
				normal = -plane.normal,
				nx = -plane.nx, ny = -plane.ny, nz = -plane.nz,
				type = plane.type
			}, planeMeta)
		end

		child = nodeIndex
		nodeIndex = nodes[child].parentNode
	end
	return list
end

local function locateBoxLeaf( iNode, tab, minX, minY, minZ, maxX, maxY, maxZ, nodes, planes, leafs )
	while iNode >= 0 do
		local node = nodes[ iNode ]
		local plane = planes[ node.planenum ]
		local nx, ny, nz = plane.nx, plane.ny, plane.nz
		-- The box corner furthest along the normal (cornerMax) and furthest against it (cornerMin)
		local loX, hiX, loY, hiY, loZ, hiZ
		if nx >= 0 then loX, hiX = minX, maxX else loX, hiX = maxX, minX end
		if ny >= 0 then loY, hiY = minY, maxY else loY, hiY = maxY, minY end
		if nz >= 0 then loZ, hiZ = minZ, maxZ else loZ, hiZ = maxZ, minZ end
		local dist = plane.dist
		if nx * hiX + ny * hiY + nz * hiZ - dist <= -TEST_EPSILON then
			iNode = node.children[2]
		elseif nx * loX + ny * loY + nz * loZ - dist >= TEST_EPSILON then
			iNode = node.children[1]
		else
			if not locateBoxLeaf( node.children[1], tab, minX, minY, minZ, maxX, maxY, maxZ, nodes, planes, leafs ) then
				return false
			end
			return locateBoxLeaf( node.children[2], tab, minX, minY, minZ, maxX, maxY, maxZ, nodes, planes, leafs )
		end
	end
	tab[#tab + 1] = leafs[ -1 -iNode ]
	return true
end

--- Returns a list of leafs within the given two positions.
--- @param iNode? number # The node index to start from. Default is 0.
--- @param point Vector # The first point
--- @param point2 Vector # The second point
--- @param add? number # The size of the border around the AABB.
--- @return BSPLeafObject[]
function meta:AABBInLeafs( iNode, point, point2, add )
	add = add or 0
	local x1, y1, z1 = point.x, point.y, point.z
	local x2, y2, z2 = point2.x, point2.y, point2.z
	local tab = {}
	locateBoxLeaf( iNode or 0, tab,
		min( x1, x2 ) - add, min( y1, y2 ) - add, min( z1, z2 ) - add,
		max( x1, x2 ) + add, max( y1, y2 ) + add, max( z1, z2 ) + add,
		self:GetNodes(), self:GetPlanes(), self:GetLeafs() )
	return tab
end

---Returns true if the AABB has parts of the outside map within.
--- @param position Vector
--- @param position2 Vector
--- @return boolean
function meta:IsAABBOutsideMap( position, position2 )
	for _, leaf in pairs( self:AABBInLeafs( 0, position, position2 ) ) do
		if leaf:IsOutsideMap() then return true end
	end
	return false
end

local function locateSphereLeaf( iNode, tab, ox, oy, oz, radius, nodes, planes, leafs)
	while iNode >= 0 do
		local node = nodes[ iNode ]
		local plane = planes[ node.planenum ]
		local d = plane.nx * ox + plane.ny * oy + plane.nz * oz - plane.dist
		if d + radius <= -TEST_EPSILON then
			iNode = node.children[2]
		elseif d - radius >= TEST_EPSILON then
			iNode = node.children[1]
		else
			if not locateSphereLeaf( node.children[1], tab, ox, oy, oz, radius, nodes, planes, leafs ) then
				return false
			end
			return locateSphereLeaf( node.children[2], tab, ox, oy, oz, radius, nodes, planes, leafs )
		end
	end
	tab[#tab + 1] = leafs[ -1 -iNode ]
	return true
end

--- Returns a list of leafs within the given sphere.
--- @param iNode number # The node index to start from. Default is 0.
--- @param origin Vector # The origin of the sphere
--- @param radius number # The radius of the sphere
--- @return BSPLeafObject[]
function meta:SphereInLeafs(iNode, origin, radius)
	local tab = {}
	locateSphereLeaf(iNode, tab, origin.x, origin.y, origin.z, radius, self:GetNodes(), self:GetPlanes(), self:GetLeafs())
	return tab
end

--- Returns true if the sphere has parts of the outside map within.
--- @param position Vector # The origin of the sphere
--- @param range number # The radius of the sphere
--- @return boolean
function meta:IsSphereOutsideMap( position, range )
	for _, leaf in pairs( self:SphereInLeafs( 0, position, range ) ) do
		if leaf:IsOutsideMap() then return true end
	end
	return false
end

--- Adds leafs intersecting between the two points.
--- @param self BSPObject
--- @param nodeIndex number
--- @param startFraction number
--- @param endFraction number
--- @param startPos Vector
--- @param endPos Vector
--- @param tab table
local function locateLineLeaf(nodes, leafs, nodeIndex, startFraction, endFraction, sx, sy, sz, ex, ey, ez, tab)
	if nodeIndex < 0 then
		tab[#tab + 1] = leafs[ -nodeIndex - 1 ]
		return
	end

	local node = nodes[nodeIndex]
	if not node then return end
	local plane = node.plane
	if not plane then return end

	local start_dist, end_dist
	local ptype, pdist = plane.type, plane.dist

	if ptype == 0 then
		start_dist = sx - pdist
		end_dist = ex - pdist
	elseif ptype == 1 then
		start_dist = sy - pdist
		end_dist = ey - pdist
	elseif ptype == 2 then
		start_dist = sz - pdist
		end_dist = ez - pdist
	else
		local nx, ny, nz = plane.nx, plane.ny, plane.nz
		start_dist = sx * nx + sy * ny + sz * nz - pdist
		end_dist = ex * nx + ey * ny + ez * nz - pdist
	end

	-- Both 0 = the line is inside the plane, the last case checks both sides
	if start_dist >= 0 and end_dist >= 0 and ( start_dist > 0 or end_dist > 0 ) then
		locateLineLeaf(nodes, leafs, node.children[1], startFraction, endFraction, sx, sy, sz, ex, ey, ez, tab)
	elseif start_dist < 0 and end_dist < 0 then
		locateLineLeaf(nodes, leafs, node.children[2], startFraction, endFraction, sx, sy, sz, ex, ey, ez, tab)
	else
		local side_id, fraction_first, fraction_second, fraction_middle;
		if start_dist < end_dist then
			side_id = 2

			local inversed_distance  = 1 / ( start_dist - end_dist )
			fraction_first = ( start_dist - FLT_EPSILON ) * inversed_distance
			fraction_second = ( start_dist + FLT_EPSILON ) * inversed_distance
		elseif( end_dist < start_dist ) then
			side_id = 1

			local inversed_distance  = 1 / ( start_dist - end_dist )
			fraction_first = ( start_dist + FLT_EPSILON ) * inversed_distance
			fraction_second = ( start_dist - FLT_EPSILON ) * inversed_distance
		else
			side_id = 1
			fraction_first = 1
			fraction_second = 0
		end

		if fraction_first < 0 then 
			fraction_first = 0
		elseif fraction_first > 1 then
			fraction_first = 1
		end

		if fraction_second < 0 then 
			fraction_second = 0
		elseif fraction_second > 1 then
			fraction_second = 1
		end

		local dx, dy, dz = ex - sx, ey - sy, ez - sz

		fraction_middle = startFraction + ( endFraction - startFraction ) * fraction_first
		locateLineLeaf( nodes, leafs, node.children[side_id], startFraction, fraction_middle,
			sx, sy, sz, sx + fraction_first * dx, sy + fraction_first * dy, sz + fraction_first * dz, tab )

		fraction_middle = startFraction + ( endFraction - startFraction ) * fraction_second
		side_id = (side_id == 1) and 2 or 1
		locateLineLeaf( nodes, leafs, node.children[side_id], fraction_middle, endFraction,
			sx + fraction_second * dx, sy + fraction_second * dy, sz + fraction_second * dz, ex, ey, ez, tab )
	end
end

--- Returns a list of leafs between startPos and endPos.
--- @param iNode number # The node index to start from. Default is 0.
--- @param startPos Vector # The start position
--- @param endPos Vector # The end position
--- @return BSPLeafObject[]
function meta:LineInLeafs(iNode, startPos, endPos)
	local tab = {}
	locateLineLeaf( self:GetNodes(), self:GetLeafs(), iNode or 0, 0, 1,
		startPos.x, startPos.y, startPos.z, endPos.x, endPos.y, endPos.z, tab )
	return tab
end

--- Returns true if the line has parts of the outside map within.
--- @param startPos Vector # The start position
--- @param endPos Vector # The end position
--- @return boolean
function meta:IsLineOutsideMap( startPos, endPos)
	for _, leaf in pairs( self:LineInLeafs( 0, startPos, endPos ) ) do
		if leaf:IsOutsideMap() then return true end
	end
	return false
end

--- Returns roughtly the leafs maximum boundary
--- @return Vector
function meta_leaf:OBBMaxs()
	return self.maxs
end

--- Returns roughtly the leafs minimums boundary
--- @return Vector
function meta_leaf:OBBMins()
	return self.mins
end

--- Returns roughtly the leafs center.
--- @return Vector
function meta_leaf:GetPos()
	return (self.mins + self.maxs) / 2
end

--- Generates a triangle list for the leaf volume by carving a large box
--- @return PolygonMeshVertex[]
function meta_leaf:GenerateVertexData()
	if self._vertData then return self._vertData end
	local carveBox = NikNaks._carveBox

	local boundary = self:GetBoundaryPlanes()
	local planelist = {}
	for _, plane in ipairs( boundary ) do
		-- Negate: carveBox keeps dot(n,p) <= dist; boundary normal points in,
		-- so we clip with -n and -dist to keep the interior.
		local n = plane.normal
		planelist[#planelist + 1] = { nx = -n.x, ny = -n.y, nz = -n.z, dist = -plane.dist }
	end

	self._vertData = carveBox( planelist )
	return self._vertData
end

--- @param self BSPObject
--- @param lumpIdx number
--- @param cacheKey string
--- @return { ambientSampleCount: number, firstAmbientSample: number }[]
local function parseAmbientIndex(self, lumpIdx, cacheKey)
	if self[cacheKey] then return self[cacheKey] end
	local data = self:GetLump(lumpIdx)
	self[cacheKey] = {}
	for i = 0, data:Size() / 32 - 1 do
		self[cacheKey][i] = {
			ambientSampleCount = data:ReadUShort(),
			firstAmbientSample = data:ReadUShort(),
		}
	end
	self:ClearLump(lumpIdx)
	return self[cacheKey]
end

--- @param self BSPObject
--- @param lumpIdx number
--- @param cacheKey string
--- @return BSPAmbientSample[]
local function parseAmbientLighting(self, lumpIdx, cacheKey)
	if self[cacheKey] then return self[cacheKey] end
	local data = self:GetLump(lumpIdx)
	self[cacheKey] = {}
	for i = 0, data:Size() / 224 - 1 do
		--- @class BSPAmbientSample
		--- @field cube BSPColorRGBExp32[]  # 6 directional ambient colors (+X,-X,+Y,-Y,+Z,-Z)
		--- @field x number                  # Sub-leaf X position (0-255 fraction of leaf bounds)
		--- @field y number
		--- @field z number
		local sample = {}
		--- @type BSPColorRGBExp32[]
		local cube = {}
		for f = 1, 6 do
			--- @class BSPColorRGBExp32
			--- @field r number        # 0-255
			--- @field g number        # 0-255
			--- @field b number        # 0-255
			--- @field exponent number # signed exponent; actual intensity = channel * 2^exponent
			cube[f] = {
				r        = data:ReadByte(),
				g        = data:ReadByte(),
				b        = data:ReadByte(),
				exponent = data:ReadSignedByte(),
			}
		end
		sample.cube = cube
		sample.x    = data:ReadByte()
		sample.y    = data:ReadByte()
		sample.z    = data:ReadByte()
		data:Skip(8) -- 1-byte pad
		self[cacheKey][i] = sample
	end
	self:ClearLump(lumpIdx)
	return self[cacheKey]
end

--- Returns the LDR leaf ambient lighting index table (lump 52).
--- One entry per leaf, indexed by leaf ID.
--- @return { ambientSampleCount: number, firstAmbientSample: number }[]
function meta:GetLeafAmbientIndex()
	return parseAmbientIndex(self, 52, "_leafAmbientIdx")
end

--- Returns the HDR leaf ambient lighting index table (lump 51).
--- One entry per leaf, indexed by leaf ID.
--- @return { ambientSampleCount: number, firstAmbientSample: number }[]
function meta:GetLeafAmbientIndexHDR()
	return parseAmbientIndex(self, 51, "_leafAmbientIdxHDR")
end

--- Returns the LDR leaf ambient lighting data (lump 56).
--- @return BSPAmbientSample[]
function meta:GetLeafAmbientLighting()
	return parseAmbientLighting(self, 56, "_leafAmbientLighting")
end

--- Returns the HDR leaf ambient lighting data (lump 55).
--- @return BSPAmbientSample[]
function meta:GetLeafAmbientLightingHDR()
	return parseAmbientLighting(self, 55, "_leafAmbientLightingHDR")
end

--- Returns the ambient lighting samples for this leaf.
--- Each sample has a 6-directional color cube and a sub-leaf position (x, y, z: 0 - 255).
--- Cube face order: 1=+X, 2=-X, 3=+Y, 4=-Y, 5=+Z, 6=-Z.
--- @param hdr boolean? # If true, uses HDR data (lump 55). Default is LDR (lump 56).
--- @return BSPAmbientSample[]
function meta_leaf:GetAmbientLighting(hdr)
	local indexTable = hdr and self.__map:GetLeafAmbientIndexHDR() or self.__map:GetLeafAmbientIndex()
	local lightTable = hdr and self.__map:GetLeafAmbientLightingHDR() or self.__map:GetLeafAmbientLighting()
	local entry = indexTable[self.__id]
	if not entry or entry.ambientSampleCount == 0 then return {} end
	local result = {}
	local base = entry.firstAmbientSample
	for i = 0, entry.ambientSampleCount - 1 do
		result[i + 1] = lightTable[base + i]
	end
	return result
end

--- Calculates the ambient color at a given world position by finding the containing leaf.
--- @param position Vector # The world position to sample.
--- @param hdr boolean? # If true, uses HDR data. Default is LDR.
--- @return Color
function meta:CalculateAmbientColor( position, hdr )
	local leaf = self:PointInLeaf( 0, position )
	if not leaf then return Color( 0, 0, 0 ) end
	return leaf:CalculateAmbientColor( position, hdr )
end

function meta:CalculateAmbientLight( position, hdr)
	local leaf = self:PointInLeaf( 0, position )
	if not leaf then return Color( 0, 0, 0 ) end

	local samples = leaf:GetAmbientLighting( hdr )
	if not samples or #samples == 0 then
		return Color( 0, 0, 0 )
	end

	-- Average all cube faces and samples together, ignoring sub-leaf position.
	local r, g, b = 0, 0, 0
	for _, sample in ipairs( samples ) do
		for f = 1, 6 do
			local c = NikNaks.ColorRGBExp32ToColor( sample.cube[f] )
			r = r + c.r
			g = g + c.g
			b = b + c.b
		end
	end
	local numColors = #samples * 6
	return Color( r / numColors, g / numColors, b / numColors )
end

function meta_leaf:CalculateAmbientColor( position, hdr )
	local samples = self:GetAmbientLighting( hdr )
	if not samples or #samples == 0 then
		return Color( 0, 0, 0 )
	end

	-- Convert position to 0-255 sub-leaf coordinates
	local leafMins = self.mins
	local leafMaxs = self.maxs
	local sizeX = leafMaxs.x - leafMins.x
	local sizeY = leafMaxs.y - leafMins.y
	local sizeZ = leafMaxs.z - leafMins.z

	local px = sizeX > 0 and clamp( ( position.x - leafMins.x ) / sizeX, 0, 1 ) * 255 or 0
	local py = sizeY > 0 and clamp( ( position.y - leafMins.y ) / sizeY, 0, 1 ) * 255 or 0
	local pz = sizeZ > 0 and clamp( ( position.z - leafMins.z ) / sizeZ, 0, 1 ) * 255 or 0

	-- Helper: convert a 6-face ambient cube to a single averaged Color using proper linear->sRGB.
	local function cubeToColor( cube )
		local r, g, b = 0, 0, 0
		for f = 1, 6 do
			local c = NikNaks.ColorRGBExp32ToColor( cube[f] )
			r = r + c.r
			g = g + c.g
			b = b + c.b
		end
		return r / 6, g / 6, b / 6
	end

	-- Single sample: no interpolation needed
	if #samples == 1 then
		local r, g, b = cubeToColor( samples[1].cube )
		return Color( clamp( r, 0, 255 ), clamp( g, 0, 255 ), clamp( b, 0, 255 ) )
	end
	-- Multiple samples: inverse-distance-squared weighting
	local totalWeight = 0
	local rr, gg, bb = 0, 0, 0

	for _, sample in ipairs( samples ) do
		local dx = px - sample.x
		local dy = py - sample.y
		local dz = pz - sample.z
		local distSqr = dx * dx + dy * dy + dz * dz
		local weight = 1 / ( distSqr + 1 )

		local r, g, b = cubeToColor( sample.cube )
		rr = rr + r * weight
		gg = gg + g * weight
		bb = bb + b * weight
		totalWeight = totalWeight + weight
	end

	if totalWeight > 0 then
		rr = rr / totalWeight
		gg = gg / totalWeight
		bb = bb / totalWeight
	end

	return Color( clamp( rr, 0, 255 ), clamp( gg, 0, 255 ), clamp( bb, 0, 255 ) )
end



local function calculateAmbientCube( leaf, position, hdr, linear )
	local samples = leaf:GetAmbientLighting( hdr )
	if not samples or #samples == 0 then return nil end

	-- How much each sample counts: all of the first if there is one, else inverse distance (in the 0-255 leaf space)
	local weights, total = {}, 0
	if #samples == 1 then
		weights[1], total = 1, 1
	else
		local mins, maxs = leaf.mins, leaf.maxs
		local sx, sy, sz = maxs.x - mins.x, maxs.y - mins.y, maxs.z - mins.z
		local px = sx > 0 and clamp( ( position.x - mins.x ) / sx, 0, 1 ) * 255 or 0
		local py = sy > 0 and clamp( ( position.y - mins.y ) / sy, 0, 1 ) * 255 or 0
		local pz = sz > 0 and clamp( ( position.z - mins.z ) / sz, 0, 1 ) * 255 or 0

		for i, sample in ipairs( samples ) do
			local dx, dy, dz = px - sample.x, py - sample.y, pz - sample.z
			weights[i] = 1 / ( dx * dx + dy * dy + dz * dz + 1 )
			total = total + weights[i]
		end
	end

	local cube = {}
	for f = 1, 6 do
		local r, g, b = 0, 0, 0
		for i, sample in ipairs( samples ) do
			local c = sample.cube[f]
			-- RGBExp32 byte mantissas contribute linear irradiance.
			local scale = 2 ^ c.exponent * ( weights[i] / total )
			r, g, b = r + c.r * scale, g + c.g * scale, b + c.b * scale
		end
		if linear then
			cube[f] = { r = r, g = g, b = b }
		else
			-- Clamp after interpolation so overbright samples keep their weight.
			cube[f] = Color( clamp( r * 255, 0, 255 ), clamp( g * 255, 0, 255 ), clamp( b * 255, 0, 255 ) )
		end
	end
	return cube
end

--- Returns the ambient light arriving from each of the six directions in GMod's color range.
--- @param position Vector
--- @param hdr boolean? # Use the HDR ambient light
--- @return Color[]?
function meta_leaf:CalculateAmbientCube( position, hdr )
	return calculateAmbientCube( self, position, hdr, false )
end

--- Returns the six directions as unclamped linear RGB for model lighting.
--- @param position Vector
--- @param hdr boolean? # Use the HDR ambient light
--- @return {r: number, g: number, b: number}[]?
function meta_leaf:CalculateAmbientCubeLinear( position, hdr )
	return calculateAmbientCube( self, position, hdr, true )
end

--- Returns the ambient light cube at a position (see BSPLeafObject:CalculateAmbientCube).
--- @param position Vector
--- @param hdr boolean? # Use the HDR ambient light
--- @return Color[]?
function meta:CalculateAmbientCube( position, hdr )
	local leaf = self:PointInLeaf( 0, position )
	if not leaf then return nil end
	return leaf:CalculateAmbientCube( position, hdr )
end

if CLIENT then
	--- Builds and caches an IMesh for the leaf volume.
	--- @param col Color? Tint color (default white)
	--- @return IMesh|false
	function meta_leaf:BuildMesh( col )
		if self._mesh ~= nil then return self._mesh end
		col = col or color_white
		local verts = self:GenerateVertexData()
		if not verts or #verts == 0 then self._mesh = false; return false end
		local cr, cg, cb, ca = col.r, col.g, col.b, col.a
		local nv = #verts
		self._mesh = Mesh()
		mesh.Begin( self._mesh, MATERIAL_TRIANGLES, nv / 3 )
		for i = 1, nv do
			local v = verts[i]
			mesh.Position( v.pos )
			mesh.Normal( v.normal )
			mesh.Color( cr, cg, cb, ca )
			mesh.TexCoord( 0, 0, 0 )
			mesh.AdvanceVertex()
		end
		mesh.End()
		table.insert( NIKNAKS_TABOMESH, self._mesh )
		return self._mesh
	end

	--- Deletes the cached mesh.
	--- @return self
	function meta_leaf:DeleteMesh()
		if self._mesh then self._mesh:Destroy() end
		self._mesh     = nil
		self._vertData = nil
		return self
	end
end
