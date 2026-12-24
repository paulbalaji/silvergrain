-- Run only the generated script, in the designated Silvergrain test catalogue.
local app = import 'LrApplication'
local tasks = import 'LrTasks'
local export = import 'LrExportSession'
local files = import 'LrFileUtils'
local dialogs = import 'LrDialogs'
local catalog = app.activeCatalog()
local expected = reuseCatalogue or root .. 'SilvergrainReference/SilvergrainReference.lrcat'
local function checkCatalog()
    assert(catalog:getPath() == expected and app.activeCatalog():getPath() == expected,
           'Open the specified SilvergrainReference test catalogue.')
end

local keys = {'ProcessVersion', 'CameraProfile', 'WhiteBalance', 'Temperature', 'Tint',
    'Exposure2012', 'Contrast2012', 'Highlights2012', 'Shadows2012', 'Whites2012', 'Blacks2012',
    'Clarity2012', 'Texture', 'Dehaze', 'Vibrance', 'Saturation', 'Sharpness',
    'LuminanceSmoothing', 'ColorNoiseReduction', 'LensProfileEnable', 'AutoLateralCA'}
local function capture(photo, name, stage, settings, lensBase)
    checkCatalog()
    if settings then
        catalog:withWriteAccessDo('Silvergrain reference', function()
            checkCatalog()
            assert(photo:getRawMetadata('path') == root .. 'inputs/' .. name, 'Input path changed')
            photo:applyDevelopSettings(settings)
        end)
        tasks.sleep(1)
    end
    local actual = photo:getDevelopSettings()
    local look = type(actual.Look) == 'table' and actual.Look.Name or '-'
    local fields = {name, stage, look}
    for _, key in ipairs(keys) do table.insert(fields, tostring(actual[key])) end
    local record = table.concat(fields, '\t')
    local values = table.concat(fields, '\t', 3)
    -- The two switch columns are last. Preserve every other recorded field,
    -- including the actual imported Look, even if it differs between frames.
    local fixed = table.concat(fields, '\t', 3, #fields - 2)
    local trace = assert(io.open(root .. (lensBase and 'lens.tsv' or 'readback.tsv'), 'a'))
    trace:write(record, '\n')
    trace:close()
    assert(tostring(actual.ProcessVersion) == process, 'Unexpected process version')
    if lensBase then
        assert(fixed == lensBase, 'Other settings changed in ' .. stage)
    elseif settings then
        assert(look == '-', 'Unexpected creative Look')
    end
    if settings then
        for _, key in ipairs(keys) do
            if settings[key] ~= nil then
                assert(actual[key] == settings[key], 'Unexpected ' .. key .. ' in ' .. stage)
            end
        end
    end
    local dest = root .. stage
    local target = dest .. '/' .. name:gsub('%.[^.]+$', '.tif')
    assert(not files.exists(target), 'Output exists')
    local session = export { photosToExport = {photo}, exportSettings = {
        LR_export_destinationType = 'specificFolder', LR_export_destinationPathPrefix = dest,
        LR_export_useSubfolder = false, LR_collisionHandling = 'skip', LR_format = 'TIFF',
        LR_export_bitDepth = 16, LR_export_colorSpace = 'ProPhotoRGB',
        LR_tiff_compressionMethod = 'compressionMethod_None', LRtiff_compressionMethod = 'compressionMethod_None',
        LR_size_doConstrain = false, LR_outputSharpeningOn = false, LR_useWatermark = false,
        LR_embeddedMetadataOption = 'copyrightOnly', LR_removeLocationMetadata = true,
        LR_reimportExportedPhoto = false, LR_renamingTokensOn = false, LR_extensionCase = 'lowercase',
        LR_export_postProcessing = 'doNothing'
    }}
    for _, rendition in session:renditions{} do
        local ok, path = rendition:waitForRender()
        assert(ok and path == target, 'Unexpected export result')
    end
    assert(files.exists(target), 'Missing output file')
    return values, fixed
end

local function sweep(photo, name, prefix, baseline)
    for _, flags in ipairs(lensSwitches) do
        local group = prefix .. flags
        local settings = {LensProfileEnable = tonumber(flags:sub(1,1)), AutoLateralCA = tonumber(flags:sub(2))}
        local first = capture(photo, name, group .. 'a', settings, baseline)
        for _, suffix in ipairs({'b', 'c'}) do
            assert(capture(photo, name, group .. suffix, nil, baseline) == first, 'Lens readback changed')
        end
    end
end

local function run()
    checkCatalog()
    assert(reuseCatalogue or #catalog:getAllPhotos() == 0, 'An empty catalogue is required')
    local v = app.versionTable()
    assert(v.major .. '.' .. v.minor == release, 'Unexpected Lightroom version')
    assert(not files.exists(root .. 'readback.tsv'), 'Start with a new run directory')
    local trace = assert(io.open(root .. 'readback.tsv', 'w'))
    trace:write(release, '\t', tostring(v.revision), '\t', tostring(v.build), '\n')
    local header = 'file\tstage\tlook\t' .. table.concat(keys, '\t') .. '\n'
    trace:write(header)
    trace:close()
    if lensSwitches then
        assert(not files.exists(root .. 'lens.tsv'), 'Lens readback exists')
        local lens = assert(io.open(root .. 'lens.tsv', 'w'))
        lens:write(header)
        lens:close()
    end
    for _, frame in ipairs(frames) do
        local name, profile = frame[1], frame[2]
        local path = root .. 'inputs/' .. name
        local photo
        checkCatalog()
        catalog:withWriteAccessDo('Import reference copy', function()
            checkCatalog()
            assert(not catalog:findPhotoByPath(path), 'Input is already in the catalogue')
            photo = catalog:addPhoto(path)
        end)
        assert(photo and photo:getRawMetadata('path') == path, 'Expected a fresh input copy')
        tasks.sleep(1)
        local imported, importBase = capture(photo, name, 'imported')
        assert(capture(photo, name, 'imported_repeat') == imported, 'Import settings changed')
        if lensSwitches then sweep(photo, name, 'I', importBase) end
        local settings = {CameraProfile = profile, Look = {}, WhiteBalance = 'As Shot',
            Exposure2012 = 0, Contrast2012 = 0, Highlights2012 = 0, Shadows2012 = 0,
            Whites2012 = 0, Blacks2012 = 0, Texture = 0, Clarity2012 = 0, Dehaze = 0,
            Vibrance = 0, Saturation = 0, Sharpness = 0, LuminanceSmoothing = 0,
            ColorNoiseReduction = 0, LensProfileEnable = 0, AutoLateralCA = 0}
        local first, neutralBase = capture(photo, name, 'neutral', settings)
        settings.Exposure2012 = 1
        capture(photo, name, 'perturbed', settings)
        settings.Exposure2012 = 0
        assert(capture(photo, name, 'repeat', settings) == first, 'Neutral settings changed')
        if lensSwitches then sweep(photo, name, 'N', neutralBase) end
    end
    local done = assert(io.open(root .. 'complete', 'w'))
    done:write(tostring(#frames), '\n')
    done:close()
end

tasks.startAsyncTask(function()
    local ok, message = tasks.pcall(run)
    if not ok then dialogs.message('Silvergrain reference stopped', tostring(message), 'critical') end
end)
