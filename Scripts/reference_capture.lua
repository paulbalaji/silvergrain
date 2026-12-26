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

-- Keep the requested Look, including its point curve, separate from the SDK's copy.
local function copyLook(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copyLook(item) end
    return result
end

local function checkLook(actual, requested)
    assert(type(actual) == 'table' and #actual == #requested, 'Missing or changed profile settings')
    for key, value in pairs(requested) do
        if type(value) == 'table' then
            checkLook(actual[key], value)
        else
            assert(actual[key] == value, 'Unexpected profile ' .. key)
        end
    end
end

local keys = {'ProcessVersion', 'CameraProfile', 'WhiteBalance', 'Temperature', 'Tint',
    'Exposure2012', 'Contrast2012', 'Highlights2012', 'Shadows2012', 'Whites2012', 'Blacks2012',
    'Clarity2012', 'Texture', 'Dehaze', 'Vibrance', 'Saturation', 'Sharpness',
    'LuminanceSmoothing', 'ColorNoiseReduction', 'LensProfileEnable', 'AutoLateralCA'}
-- Only the export destination changes. Catalogue and Develop guards stay bound to the first input.
local output, temperature, tint, detailSettings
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
    -- Lightroom sometimes omits As Shot values on an unselected RAW.
    -- Only consult Develop for the newly imported input after verifying its selection.
    if not actual.Temperature or not actual.Tint then
        local view = import 'LrApplicationView'
        local ctrl = import 'LrDevelopController'
        -- A reused catalogue may still be filtered to an earlier run's folder.
        -- Select only this batch before asking Develop for the As Shot values.
        local folder = assert(catalog:getFolderByPath(root .. 'inputs'), 'Missing input folder')
        assert(folder:getPath() == root .. 'inputs', 'Unexpected input folder')
        catalog:setActiveSources({folder})
        tasks.sleep(0.5)
        checkCatalog()
        catalog:setSelectedPhotos(photo, {photo})
        view.switchToModule('develop')
        for attempt = 1, 30 do
            tasks.sleep(0.2)
            checkCatalog()
            if catalog:getTargetPhoto() == photo and view.getCurrentModuleName() == 'develop' then
                actual = photo:getDevelopSettings()
                if actual.Temperature and actual.Tint then break end
                if attempt >= 10 then
                    actual.Temperature = ctrl.getValue('Temperature')
                    actual.Tint = ctrl.getValue('Tint')
                    if actual.Temperature and actual.Tint then break end
                end
            end
        end
    end
    assert(actual.Temperature and actual.Tint, 'Missing white balance in ' .. stage)
    if #outputs > 1 and stage ~= 'imported' and stage ~= 'imported_repeat' then
        if not temperature then temperature, tint = actual.Temperature, actual.Tint end
        assert(actual.Temperature == temperature and actual.Tint == tint, 'White balance changed in ' .. stage)
    end
    local pair = stage:gsub('_repeat$', '')
    local isLook = pair == 'look' or pair == 'colour' or pair == 'sharp' or pair == 'both'
    if detailGrid and isLook then
        -- Some settings can be absent when the corresponding amount is zero.
        if stage == 'look' then detailSettings = {} end
        for _, key in ipairs({'SharpenRadius', 'SharpenDetail', 'SharpenEdgeMasking',
                              'ColorNoiseReductionDetail', 'ColorNoiseReductionSmoothness'}) do
            if actual[key] ~= nil then
                assert(detailSettings[key] == nil or detailSettings[key] == actual[key],
                       'Changed ' .. key .. ' in ' .. stage)
                detailSettings[key] = actual[key]
            end
        end
    end
    local off = pair == 'off'
    local isMono = off or pair == 'mono'
    local look = type(actual.Look) == 'table' and actual.Look.Name or '-'
    local fields = {name, stage, look}
    for _, key in ipairs(keys) do table.insert(fields, tostring(actual[key])) end
    local record = table.concat(fields, '\t')
    local values = table.concat(fields, '\t', 3)
    -- The two switch columns are last. Preserve every other recorded field,
    -- including the actual imported Look, even if it differs between frames.
    local fixed = table.concat(fields, '\t', 3, #fields - 2)
    local file = (isLook or isMono) and pair .. '.tsv' or lensBase and 'lens.tsv' or 'readback.tsv'
    local trace = assert(io.open(output .. file, 'a'))
    trace:write(record, '\n')
    trace:close()
    assert(tostring(actual.ProcessVersion) == process, 'Unexpected process version')
    if lensBase then
        assert(fixed == lensBase, 'Other settings changed in ' .. stage)
    elseif isMono then
        checkLook(actual, {Look = monochrome, ConvertToGrayscale = true, Clarity2012 = off and -8 or 0,
                           ToneCurvePV2012 = {0, 0, 255, 255}})
        assert(actual.Vibrance == nil and actual.Saturation == nil and not actual.AutoGrayscaleMix,
               'Unexpected colour controls in ' .. stage)
        for _, hue in ipairs({'Red', 'Orange', 'Yellow', 'Green', 'Aqua', 'Blue', 'Purple', 'Magenta'}) do
            assert(actual['GrayMixer' .. hue] == 0, 'Unexpected grey mix in ' .. stage)
        end
    elseif isLook and colorLook then
        checkLook(actual, {Look = colorLook, ConvertToGrayscale = false})
    elseif settings then
        assert(look == (isLook and lookPair or '-'), 'Unexpected creative Look')
        if settings.ConvertToGrayscale == false then
            assert(actual.ConvertToGrayscale == false, 'Monochrome treatment was not reset')
        end
    end
    if settings then
        for _, key in ipairs(keys) do
            if settings[key] ~= nil then
                assert(actual[key] == settings[key], 'Unexpected ' .. key .. ' in ' .. stage)
            end
        end
    end
    local dest = output .. stage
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

local function startReadback(output, v)
    assert(not files.exists(output .. 'readback.tsv'), 'Start with a new run directory')
    local trace = assert(io.open(output .. 'readback.tsv', 'w'))
    trace:write(release, '\t', tostring(v.revision), '\t', tostring(v.build), '\n')
    local header = 'file\tstage\tlook\t' .. table.concat(keys, '\t') .. '\n'
    trace:write(header)
    trace:close()
    if lookPair then
        local traces = {'look.tsv'}
        if isolateColorNoise then table.insert(traces, 'colour.tsv') end
        if detailGrid then
            table.insert(traces, 'sharp.tsv')
            table.insert(traces, 'both.tsv')
        end
        if monochrome then table.insert(traces, 'mono.tsv') end
        if isolateClarity then table.insert(traces, 'off.tsv') end
        for _, file in ipairs(traces) do
            assert(not files.exists(output .. file), 'Look readback exists')
            local extra = assert(io.open(output .. file, 'w'))
            extra:write(header)
            extra:close()
        end
    end
    if lensSwitches then
        assert(not files.exists(output .. 'lens.tsv'), 'Lens readback exists')
        local lens = assert(io.open(output .. 'lens.tsv', 'w'))
        lens:write(header)
        lens:close()
    end
end

local function run()
    checkCatalog()
    assert(reuseCatalogue or #catalog:getAllPhotos() == 0, 'An empty catalogue is required')
    local v = app.versionTable()
    assert(v.major .. '.' .. v.minor == release, 'Unexpected Lightroom version')
    for _, destination in ipairs(outputs) do
        assert(not files.exists(destination .. "complete"), 'Run already completed')
        startReadback(destination, v)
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
        temperature, tint = nil, nil
        for _, destination in ipairs(outputs) do
            output = destination
            local imported, importBase = capture(photo, name, 'imported')
            assert(capture(photo, name, 'imported_repeat') == imported, 'Import settings changed')
            if lensSwitches then sweep(photo, name, 'I', importBase) end
        end
        for index, destination in ipairs(outputs) do
            output = destination
            local lookExposure = index == 2 and 1 or lookExposure
            local settings = {CameraProfile = profile, Look = {}, WhiteBalance = 'As Shot',
                Exposure2012 = 0, Contrast2012 = 0, Highlights2012 = 0, Shadows2012 = 0,
                Whites2012 = 0, Blacks2012 = 0, Texture = 0, Clarity2012 = 0, Dehaze = 0,
                Vibrance = 0, Saturation = 0, Sharpness = 0, LuminanceSmoothing = 0,
                ColorNoiseReduction = 0, LensProfileEnable = 0, AutoLateralCA = 0}
            if lookPair then
                if #outputs > 1 then settings.ConvertToGrayscale = false end
                settings.Exposure2012 = lookExposure
                settings.Look = copyLook(colorLook)
                local withLook = capture(photo, name, 'look', settings)
                assert(capture(photo, name, 'look_repeat') == withLook, 'Look readback changed')
                if isolateColorNoise then
                    settings.ColorNoiseReduction = 25
                    local colour = capture(photo, name, 'colour', settings)
                    assert(capture(photo, name, 'colour_repeat') == colour, 'Colour noise readback changed')
                    settings.ColorNoiseReduction = 0
                end
                if detailGrid then
                    settings.Sharpness = 40
                    local sharp = capture(photo, name, 'sharp', settings)
                    assert(capture(photo, name, 'sharp_repeat') == sharp, 'Sharpening readback changed')
                    settings.ColorNoiseReduction = 25
                    local both = capture(photo, name, 'both', settings)
                    assert(capture(photo, name, 'both_repeat') == both, 'Combined detail readback changed')
                    settings.Sharpness, settings.ColorNoiseReduction = 0, 0
                end
                if monochrome then
                    local gray = capture(photo, name, 'mono', {
                        CameraProfile = profile, Exposure2012 = lookExposure, Sharpness = 0, ColorNoiseReduction = 0,
                        ConvertToGrayscale = true, Look = copyLook(monochrome)})
                    assert(capture(photo, name, 'mono_repeat') == gray, 'Monochrome readback changed')
                    if isolateClarity then
                        local cancelled = capture(photo, name, 'off', {Clarity2012 = -8})
                        assert(capture(photo, name, 'off_repeat') == cancelled, 'Clarity readback changed')
                    end
                    settings.ConvertToGrayscale = false
                end
                settings.Look = {}
                settings.Exposure2012 = 0
            end
            local first, neutralBase = capture(photo, name, 'neutral', settings)
            settings.Exposure2012 = 1
            capture(photo, name, 'perturbed', settings)
            settings.Exposure2012 = 0
            assert(capture(photo, name, 'repeat', settings) == first, 'Neutral settings changed')
            if lensSwitches then sweep(photo, name, 'N', neutralBase) end
        end
    end
    for _, destination in ipairs(outputs) do
        local done = assert(io.open(destination .. 'complete', 'w'))
        done:write(tostring(#frames), '\n')
        done:close()
    end
end

tasks.startAsyncTask(function()
    local ok, message = tasks.pcall(run)
    if not ok then dialogs.message('Silvergrain reference stopped', tostring(message), 'critical') end
end)
