# Build derived translation units only for the audited 0.22.2 sources.
# Row scheduling leaves the vendor's arithmetic, gamma, flip, and strides intact.
option(FM_PARALLEL_RAW_ROWS "Bounded RAW colour and output row workers" ON)
if(WIN32 AND MINGW AND FM_PARALLEL_RAW_ROWS)
    set(post "${SPEKTRALAB_LIBRAW_SOURCE}/src/postprocessing")
    set(colour "${post}/postprocessing_utils.cpp")
    set(copy "${post}/mem_image.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${colour}" "${copy}")
    file(SHA256 "${colour}" colour_sha)
    file(SHA256 "${copy}" copy_sha)
    if(colour_sha STREQUAL "e8f9e4eba7c473eb19ab271bd149e6110fef0eb55a601e9a2db6466a20675ebf"
       AND copy_sha STREQUAL "8555fd3f58f1936f6497175eb663cc1ec252f13091a0958d8e82116e7cea50c6")
        file(READ "${colour}" body)
        string(REPLACE "  if (libraw_internal_data.internal_output_params.raw_color)" [=[
  // Independent pixels. Each lane accumulates a private integer histogram.
  const unsigned lanes = fmraw::lanes(size_t(S.height)*S.width);
  if (lanes>1 && !libraw_internal_data.internal_output_params.raw_color && imgdata.idata.colors==3)
  {
    using Bins = int[LIBRAW_HISTOGRAM_SIZE];
    std::unique_ptr<Bins[]> bins(new(std::nothrow) Bins[3*lanes]());
    if (bins) {
      fmraw::ranges(lanes,size_t(S.width)*S.height,[&](unsigned lane,size_t begin,size_t end) {
        auto* hist=bins.get()+3*lane;
        for(size_t i=begin;i<end;++i) {
          ushort* pixel=imgdata.image[i];
          float rgb[3];
          for(unsigned channel=0;channel<3;channel++)
            rgb[channel]=out_cam[channel][0]*pixel[0]+out_cam[channel][1]*pixel[1]+out_cam[channel][2]*pixel[2];
          for(unsigned channel=0;channel<3;channel++) {
            pixel[channel]=CLIP((int)rgb[channel]);
            hist[channel][pixel[channel]>>3]++;
          }
        }
      });
      for(unsigned i=0;i<3*lanes;i++)
        for(unsigned k=0;k<LIBRAW_HISTOGRAM_SIZE;k++)
          libraw_internal_data.output_data.histogram[i%3][k]+=bins[i][k];
      return;
    }
  }
  if (libraw_internal_data.internal_output_params.raw_color)]=] body "${body}")
        string(REPLACE "  if (C.cblack[4] && C.cblack[5])"
            "  fmraw::ranges(fmraw::lanes(size),size,[&](unsigned,size_t begin,size_t end) {\n  if (C.cblack[4] && C.cblack[5])" body "${body}")
        string(REPLACE "for (unsigned i = 0; i < size; i++)" "for (unsigned i=begin;i<end;i++)" body "${body}")
        string(REGEX REPLACE "}\n?[ \t\r\n]*$" "  });\n}\n" body "${body}")
        set(libraw_include "#include \"fm_raw_rows.hpp\"\n#include \"internal/libraw_cxx_defs.h\"")
        string(REPLACE "#include \"../../internal/libraw_cxx_defs.h\"" "${libraw_include}" body "${body}")
        set(fm_colour "${CMAKE_CURRENT_BINARY_DIR}/fm_colour.cpp")
        file(CONFIGURE OUTPUT "${fm_colour}" CONTENT "@body@" @ONLY)
        file(READ "${copy}" body)
        string(REPLACE "#include \"../../internal/libraw_cxx_defs.h\"" "${libraw_include}" body "${body}")
        string(REPLACE "  for (row = 0; row < S.height; row++, soff += rstep)" [=[
  const int rowStep = S.width*cstep+rstep;
  const int initial = soff;
  fmraw::ranges(fmraw::lanes(size_t(S.width)*S.height),S.height,[&](unsigned,size_t begin,size_t end){
  int c, col;
  uchar *ppm;
  ushort *ppm2;
  int soff = initial + int(begin)*rowStep;
  for (int row = int(begin); row < int(end); row++, soff += rstep)]=] body "${body}")
        string(REPLACE "  S.iheight = s_iheight;" "  });\n  S.iheight = s_iheight;" body "${body}")
        set(fm_copy "${CMAKE_CURRENT_BINARY_DIR}/fm_mem_image.cpp")
        file(CONFIGURE OUTPUT "${fm_copy}" CONTENT "@body@" @ONLY)
        list(REMOVE_ITEM libraw_sources "${colour}" "${copy}")
        list(APPEND libraw_sources "${fm_colour}" "${fm_copy}")
        set_source_files_properties("${fm_colour}" "${fm_copy}" PROPERTIES INCLUDE_DIRECTORIES "${CMAKE_CURRENT_LIST_DIR}")
    else()
        message(STATUS "Using unmodified LibRaw colour and image output")
    endif()
endif()
