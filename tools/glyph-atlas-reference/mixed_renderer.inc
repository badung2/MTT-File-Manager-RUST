enum class Mode { Gray, Rgb, Mixed };

class NativePainter final : public IDWriteTextRenderer {
    volatile LONG refs_ = 1;
    ID2D1RenderTarget* target_;
    ID2D1Brush* ink_;
    Mode mode_;
    bool opaque_;

    static bool LatinOnly(const DWRITE_GLYPH_RUN_DESCRIPTION* desc) {
        bool latin = false;
        if (!desc || !desc->string) return false;
        for (UINT i=0;i<desc->stringLength;++i) {
            const wchar_t c = desc->string[i];
            if ((L'a'<=c && c<=L'z') || (L'A'<=c && c<=L'Z') ||
                (L'0'<=c && c<=L'9') || (0x00C0<=c && c<=0x024F)) {
                latin = true;
            } else if ((0x20<=c && c<=0x7E) || c==0x00A0 || (0x2000<=c && c<=0x206F)
                || (0x0300<=c && c<=0x036F)) {
                // Punctuation, spacing and combining accents inherit the run's script.
            } else {
                return false;
            }
        }
        return latin;
    }

public:
    unsigned rgb_runs = 0, gray_runs = 0;
    NativePainter(ID2D1RenderTarget* target, ID2D1Brush* ink, Mode mode, bool opaque)
        : target_(target), ink_(ink), mode_(mode), opaque_(opaque) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (id==__uuidof(IUnknown) || id==__uuidof(IDWritePixelSnapping) ||
            id==__uuidof(IDWriteTextRenderer)) {
            *out = static_cast<IDWriteTextRenderer*>(this);
            AddRef();
            return S_OK;
        }
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs_); }
    ULONG STDMETHODCALLTYPE Release() override {
        const LONG remaining = InterlockedDecrement(&refs_);
        if (!remaining) delete this;
        return remaining;
    }
    HRESULT STDMETHODCALLTYPE IsPixelSnappingDisabled(void*, BOOL* disabled) override {
        *disabled = FALSE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetCurrentTransform(void*, DWRITE_MATRIX* transform) override {
        D2D1_MATRIX_3X2_F matrix;
        target_->GetTransform(&matrix);
        *transform = {matrix._11, matrix._12, matrix._21, matrix._22, matrix._31, matrix._32};
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPixelsPerDip(void*, FLOAT* pixels_per_dip) override {
        FLOAT x, y;
        target_->GetDpi(&x,&y);
        *pixels_per_dip = x / 96.0f;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DrawGlyphRun(void*, FLOAT x, FLOAT y, DWRITE_MEASURING_MODE measure,
        const DWRITE_GLYPH_RUN* glyphs, const DWRITE_GLYPH_RUN_DESCRIPTION* description,
        IUnknown*) override {
        const bool rgb = opaque_ && (mode_==Mode::Rgb ||
            (mode_==Mode::Mixed && LatinOnly(description)));
        if (rgb) ++rgb_runs; else ++gray_runs;
        target_->SetTextAntialiasMode(rgb ? D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE
                                         : D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        target_->DrawGlyphRun(D2D1::Point2F(x,y), glyphs, ink_, measure);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DrawUnderline(void*, FLOAT x, FLOAT y,
        const DWRITE_UNDERLINE* line, IUnknown*) override {
        target_->FillRectangle(D2D1::RectF(x,y+line->offset,x+line->width,y+line->offset+line->thickness),ink_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DrawStrikethrough(void*, FLOAT x, FLOAT y,
        const DWRITE_STRIKETHROUGH* line, IUnknown*) override {
        target_->FillRectangle(D2D1::RectF(x,y+line->offset,x+line->width,y+line->offset+line->thickness),ink_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DrawInlineObject(void* ctx, FLOAT x, FLOAT y, IDWriteInlineObject* object,
        BOOL sideways, BOOL rtl, IUnknown* effect) override {
        return object->Draw(ctx, this, x, y, sideways, rtl, effect);
    }
};
