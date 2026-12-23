/* Included at the end of dlls/winegstreamer/main.c: what Proton's wmadmod.dll and iyuv_32.dll ask this file for. */
HRESULT WINAPI winegstreamer_create_wma_decoder(IUnknown *outer, REFIID riid, void **out)
{
    IUnknown *decoder;
    HRESULT hr = wma_decoder_create(outer, &decoder);

    if (FAILED(hr)) return hr;
    hr = IUnknown_QueryInterface(decoder, riid, out);
    IUnknown_Release(decoder);
    return hr;
}

HRESULT WINAPI winegstreamer_create_color_converter(IMFTransform **out)
{
    IUnknown *converter;
    HRESULT hr = color_convert_create(NULL, &converter);

    if (FAILED(hr)) return hr;
    hr = IUnknown_QueryInterface(converter, &IID_IMFTransform, (void **)out);
    IUnknown_Release(converter);
    return hr;
}
