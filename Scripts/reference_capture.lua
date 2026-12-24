-- Run only the generated script, with a fresh, disposable catalogue.
local app = import 'LrApplication'
local tasks = import 'LrTasks'
local export = import 'LrExportSession'
local files = import 'LrFileUtils'
local dialogs = import 'LrDialogs'
local catalog = app.activeCatalog()
local expected = root .. 'SilvergrainReference/SilvergrainReference.lrcat'
local function checkCatalog()
    assert(catalog:getPath() == expected and app.activeCatalog():getPath() == expected,
           'Open the empty SilvergrainReference catalogue in the prepared folder.')
end

local keys = {'ProcessVersion', 'CameraProfile', 'WhiteBalance', 'Temperature', 'Tint',
    'Exposure2012', 'Contrast2012', 'Highlights2012', 'Shadows2012', 'Whites2012', 'Blacks2012',
    'Clarity2012', 'Texture', 'Dehaze', 'Vibrance', 'Saturation', 'Sharpness',
    'LuminanceSmoothing', 'ColorNoiseReduction', 'LensProfileEnable', 'AutoLateralCA'}
local function capture(photo, name, stage, settings)
    checkCatalog()
    if settings then
        catalog:withWriteAccessDo('Silvergrain reference', function()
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
    local trace = assert(io.open(root .. 'readback.tsv', 'a'))
    trace:write(record, '\n')
    trace:close()
    assert(tostring(actual.ProcessVersion) == process, 'Unexpected process version')
    if settings then
        assert(look == '-', 'Unexpected creative Look')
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
    return values
end

local function run()
    checkCatalog()
    assert(#catalog:getAllPhotos() == 0, 'An empty catalogue is required')
    local v = app.versionTable()
    assert(v.major .. '.' .. v.minor == release, 'Unexpected Lightroom version')
    assert(not files.exists(root .. 'readback.tsv'), 'Start with a new run directory')
    local trace = assert(io.open(root .. 'readback.tsv', 'w'))
    trace:write(release, '\t', tostring(v.revision), '\t', tostring(v.build), '\n')
    trace:write('file\tstage\tlook\t', table.concat(keys, '\t'), '\n')
    trace:close()
    for _, frame in ipairs(frames) do
        local name, profile = frame[1], frame[2]
        local photo
        checkCatalog()
        catalog:withWriteAccessDo('Import reference copy', function()
            photo = catalog:addPhoto(root .. 'inputs/' .. name)
        end)
        assert(photo, 'Import failed')
        tasks.sleep(1)
        local imported = capture(photo, name, 'imported')
        assert(capture(photo, name, 'imported_repeat') == imported, 'Import settings changed')
        local settings = {CameraProfile = profile, Look = {}, WhiteBalance = 'As Shot',
            Exposure2012 = 0, Contrast2012 = 0, Highlights2012 = 0, Shadows2012 = 0,
            Whites2012 = 0, Blacks2012 = 0, Texture = 0, Clarity2012 = 0, Dehaze = 0,
            Vibrance = 0, Saturation = 0, Sharpness = 0, LuminanceSmoothing = 0,
            ColorNoiseReduction = 0, LensProfileEnable = 0, AutoLateralCA = 0}
        local first = capture(photo, name, 'neutral', settings)
        settings.Exposure2012 = 1
        capture(photo, name, 'perturbed', settings)
        settings.Exposure2012 = 0
        assert(capture(photo, name, 'repeat', settings) == first, 'Neutral settings changed')
    end
    local done = assert(io.open(root .. 'complete', 'w'))
    done:write(tostring(#frames), '\n')
    done:close()
end

tasks.startAsyncTask(function()
    local ok, message = tasks.pcall(run)
    if not ok then dialogs.message('Silvergrain reference stopped', tostring(message), 'critical') end
end)
