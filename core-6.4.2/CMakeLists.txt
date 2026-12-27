# These must be set before the OBJECT libraries below are defined so the flags/defines
# apply to their compilation. WIN_MVC selects the MSVC code paths in the CLIPS source.
if(WIN32)
	add_definitions(-DWIN_MVC=1)
	add_definitions(-D_CRT_SECURE_NO_WARNINGS)
	# --- static-cli: statically link the MSVC runtime (FIXED 2026-12-22) ----------
	# The old attempt was `set_property(TARGET clipscli PROPERTY MSVC_RUNTIME_LIBRARY
	# "MultiThreaded")` down beside the clipscli target, and it did NOTHING:
	# MSVC_RUNTIME_LIBRARY picks /MT vs /MD for a target's OWN translation units, and
	# `add_executable(clipscli)` has none -- every object comes from the `main` OBJECT
	# library and clips-static, which kept the default /MD. Measured: the "static" CLI
	# imported VCRUNTIME140.dll and the whole api-ms-win-crt-* set, exactly like the
	# dynamic one.
	#
	# It has to be the VARIABLE, set HERE, before any add_library below: the variable
	# initialises the property on every target created afterwards, which is the only
	# way to reach ~150 OBJECT libraries. (Per-target is not an option -- `clips`
	# SHARED and `clips-static` link the SAME objects, compiled once, so they cannot
	# differ; and setting it on clips-static alone while the objects stay /MD is an
	# LNK2038 RuntimeLibrary mismatch.) Requires CMP0091 NEW, i.e. the 3.26 floor in
	# the top-level CMakeLists.
	#
	# Verified: clipscli.exe 828 KB with CRT imports -> 1102 KB with NONE.
	if(static-cli)
		set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")
	endif()
else()
	set(CMAKE_C_OUTPUT_EXTENSION .o)
	add_compile_options("-fpic")
	# Match the upstream Makefile `release` recipe: `-std=c99 -O3 -fno-strict-aliasing` plus
	# the `-D<CLIPS_OS>` define (-O3 already comes from the CMake Release config).
	#   * -fno-strict-aliasing: without it, gcc arm64 miscompiles CLIPS's aliasing violations
	#     (009_STRING_BDI fails on arm64).
	#   * -DLINUX / -DDARWIN: setup.h defaults these to 0 and falls back to GENERIC=1 unless
	#     defined, so without this we were NOT compiling the OS-specific sysdep code paths.
	add_compile_options("-std=c99" "-fno-strict-aliasing")
	if(APPLE)
		add_definitions(-DDARWIN)
	else()
		add_definitions(-DLINUX)
	endif()
endif()
set( OBJNAMES
        agenda analysis argacces bload bmathfun bsave
        classcom classexm classfun classinf classini
        classpsr clsltpsr commline conscomp constrct
        constrnt crstrtgy cstrcbin cstrccom cstrcpsr
        cstrnbin cstrnchk cstrncmp cstrnops cstrnpsr
        cstrnutl default defins developr dffctbin dffctbsc
        dffctcmp dffctdef dffctpsr dffnxbin dffnxcmp dffnxexe
        dffnxfun dffnxpsr dfinsbin dfinscmp drive emathfun
        engine envrnmnt envrnbld evaluatn expressn exprnbin
        exprnops exprnpsr extnfunc factbin factbld factcmp
        factcom factfun factgen facthsh factfile factlhs factmch
        factmngr factprt factqpsr factqury factrete factrhs
        filecom filertr fileutil generate genrcbin genrccmp
        genrccom genrcexe genrcfun genrcpsr globlbin globlbsc
        globlcmp globlcom globldef globlpsr immthpsr incrrset
        inherpsr inscom insfile insfun insmngr insmoddp
        insmult inspsr insquery insqypsr iofun lgcldpnd
        memalloc miscfun modulbin modulbsc modulcmp moduldef
        modulpsr modulutl msgcom msgfun msgpass msgpsr
        multifld multifun objbin objcmp objrtbin objrtbld
        objrtcmp objrtfnx objrtgen objrtmch parsefun pattern
        pprint prccode prcdrfun prcdrpsr prdctfun prntutil
        proflfun reorder reteutil retract router rulebin
        rulebld rulebsc rulecmp rulecom rulecstr ruledef
        ruledlt rulelhs rulepsr scanner sortfun strngfun
        strngrtr symblbin symblcmp symbol sysdep textpro
        tmpltbin tmpltbsc tmpltcmp tmpltdef tmpltfun tmpltlhs
        tmpltpsr tmpltrhs tmpltutl userdata userfunctions
        utility watch
)

# --- build-time patches to vendored CLIPS source -----------------------------
# ⚠ MUST STAY ABOVE EVERY add_library() BELOW. The block sets ENVRNBLD_SOURCE /
# COMMLINE_SOURCE, and CMake variables are not lazily evaluated -- a target created
# before this point reads an EMPTY value. add_library(commline ...) is one of the
# first targets in this file, which is why this sits here rather than beside the
# targets it affects.
option(patch-642 "apply patches/core-6.4.2/*.patch to the 6.4.2 build" ON)

# Sources that a patch rewrites are compiled from the patched COPY. Keep this list
# and PATCH_642_FILES in step; each entry is <source> -> <variable the add_library
# below reads>.
set(ENVRNBLD_SOURCE envrnbld.c)
set(COMMLINE_SOURCE  commline.c)
set(MISCFUN_SOURCE   miscfun.c)
set(SORTFUN_SOURCE   sortfun.c)
set(FACTRHS_SOURCE   factrhs.c)
set(EVALUATN_SOURCE  evaluatn.c)

if (patch-642)
    # ⚠ ONE ENTRY PER PATCH, and each patch must touch ONLY files listed above.
    # A patch that edits a HEADER cannot work this way -- every file including it
    # would need the patched copy ahead of the source dir on the include path -- so
    # keep patches single-source. (The stdin-EOF fix was deliberately rewritten to
    # avoid a commline.h change for exactly this reason.)
    set(PATCH_642_FILES
        "clips-642-garbage-fact-teardown.patch"   # envrnbld.c -- see patches/README.md
        "clips-642-stdin-eof-spin.patch"         # commline.c -- see patches/README.md
        "clips-642-funcall-dangling-constructs.patch"
		"clips-642-sort-dangling-constructs.patch"          # sortfun.c
		"clips-642-stringtofact-dangling-constructs.patch"  # factrhs.c
		"clips-642-fcbcall-dangling-constructs.patch")      # evaluatn.c  # miscfun.c  -- see patches/README.md

    find_program(PATCH_EXECUTABLE
        NAMES patch patch.exe
        HINTS "$ENV{ProgramFiles}/Git/usr/bin" "$ENV{ProgramW6432}/Git/usr/bin"
              "$ENV{ProgramFiles\(x86\)}/Git/usr/bin" "C:/Program Files/Git/usr/bin")

    if (NOT PATCH_EXECUTABLE)
        message(FATAL_ERROR
            "patch-642=ON but no `patch` program was found.\n"
            "Install one (Linux: patch; macOS: Xcode CLT; Windows: Git for Windows "
            "ships patch.exe in <Git>/usr/bin), or configure with -Dpatch-642=OFF.")
    endif ()

    set(PATCHED_SRC_DIR "${CMAKE_CURRENT_BINARY_DIR}/patched-src")
    file(MAKE_DIRECTORY "${PATCHED_SRC_DIR}")

    # COPYONLY, so every reconfigure overwrites the (possibly already-patched) copy
    # with pristine source before patching again -- that is what makes this
    # idempotent. It also registers each source as a configure dependency.
    configure_file(envrnbld.c "${PATCHED_SRC_DIR}/envrnbld.c" COPYONLY)
    configure_file(commline.c "${PATCHED_SRC_DIR}/commline.c" COPYONLY)
    configure_file(miscfun.c  "${PATCHED_SRC_DIR}/miscfun.c"  COPYONLY)
    configure_file(sortfun.c  "${PATCHED_SRC_DIR}/sortfun.c"  COPYONLY)
    configure_file(factrhs.c  "${PATCHED_SRC_DIR}/factrhs.c"  COPYONLY)
    configure_file(evaluatn.c "${PATCHED_SRC_DIR}/evaluatn.c" COPYONLY)

    foreach (_p IN LISTS PATCH_642_FILES)
        set(_pf "${CMAKE_CURRENT_SOURCE_DIR}/../patches/core-6.4.2/${_p}")
        if (NOT EXISTS "${_pf}")
            message(FATAL_ERROR
                "patch-642=ON but a patch is missing:\n  ${_pf}\n"
                "Restore it, or configure with -Dpatch-642=OFF to build upstream "
                "6.4.2 as shipped.")
        endif ()
        # Editing a patch must re-run configure, or a stale patched copy survives.
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${_pf}")

        execute_process(
            COMMAND "${PATCH_EXECUTABLE}" -p1 -i "${_pf}"
            WORKING_DIRECTORY "${PATCHED_SRC_DIR}"
            RESULT_VARIABLE _rc
            OUTPUT_VARIABLE _out
            ERROR_VARIABLE  _out)

        if (NOT _rc EQUAL 0)
            message(FATAL_ERROR
                "failed to apply ${_pf} (exit ${_rc}):\n${_out}\n"
                "If upstream source changed, the patch needs rebasing. "
                "Configure with -Dpatch-642=OFF to build 6.4.2 as shipped.")
        endif ()
        message(STATUS "core-6.4.2: applied ${_p} to a build-tree copy")
    endforeach ()

    set(ENVRNBLD_SOURCE "${PATCHED_SRC_DIR}/envrnbld.c")
    set(COMMLINE_SOURCE  "${PATCHED_SRC_DIR}/commline.c")
    set(MISCFUN_SOURCE   "${PATCHED_SRC_DIR}/miscfun.c")
    set(SORTFUN_SOURCE   "${PATCHED_SRC_DIR}/sortfun.c")
    set(FACTRHS_SOURCE   "${PATCHED_SRC_DIR}/factrhs.c")
    set(EVALUATN_SOURCE  "${PATCHED_SRC_DIR}/evaluatn.c")
endif()

add_library(agenda OBJECT agenda.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h engine.h lgcldpnd.h retract.h
        memalloc.h modulutl.h scanner.h prntutil.h reteutil.h rulecom.h
        router.h rulebsc.h strngrtr.h sysdep.h watch.h)

add_library(analysis OBJECT analysis.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h cstrnchk.h constrnt.h evaluatn.h cstrnutl.h cstrnops.h
        exprnpsr.h extnfunc.h expressn.h exprnops.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h multifld.h symbol.h match.h
        network.h ruledef.h agenda.h crstrtgy.h conscomp.h symblcmp.h
        cstrccom.h objrtmch.h scanner.h generate.h analysis.h reorder.h
        pattern.h memalloc.h modulutl.h prntutil.h router.h rulecstr.h
        rulepsr.h watch.h)

add_library(argacces OBJECT argacces.c setup.h envrnmnt.h entities.h usrsetup.h
        cstrnchk.h constrnt.h evaluatn.h constant.h extnfunc.h expressn.h
        exprnops.h constrct.h userdata.h moduldef.h utility.h insfun.h
        object.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h factmngr.h
        tmpltdef.h factbld.h facthsh.h inscom.h prntutil.h router.h sysdep.h
        argacces.h)

add_library(bload OBJECT bload.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h bsave.h cstrnbin.h exprnpsr.h
        scanner.h memalloc.h prntutil.h router.h bload.h exprnbin.h sysdep.h
        symblbin.h)

add_library(bmathfun OBJECT bmathfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h prntutil.h router.h bmathfun.h)

add_library(bsave OBJECT bsave.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h bload.h exprnbin.h sysdep.h
        symblbin.h cstrnbin.h exprnpsr.h scanner.h memalloc.h prntutil.h
        router.h bsave.h)

add_library(classcom OBJECT classcom.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h argacces.h classfun.h scanner.h classcom.h classini.h
        modulutl.h msgcom.h msgpass.h prntutil.h router.h)

add_library(classexm OBJECT classexm.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h classcom.h
        classfun.h scanner.h classini.h memalloc.h msgcom.h msgpass.h msgfun.h
        prntutil.h router.h strngrtr.h sysdep.h classexm.h)

add_library(classfun OBJECT classfun.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h classcom.h classini.h cstrcpsr.h strngfun.h inscom.h
        insmngr.h memalloc.h modulutl.h scanner.h msgfun.h msgpass.h
        prntutil.h router.h classfun.h)

add_library(classinf OBJECT classinf.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h classcom.h
        classexm.h classfun.h scanner.h classini.h memalloc.h msgcom.h
        msgpass.h msgfun.h prntutil.h classinf.h)

add_library(classini OBJECT classini.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classexm.h
        classfun.h scanner.h classinf.h classpsr.h cstrcpsr.h strngfun.h
        inscom.h memalloc.h modulpsr.h modulutl.h msgcom.h msgpass.h watch.h
        defins.h insquery.h bload.h exprnbin.h sysdep.h symblbin.h objbin.h
        objcmp.h objrtbld.h objrtfnx.h classini.h)

add_library(classpsr OBJECT classpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h classcom.h classfun.h scanner.h clsltpsr.h cstrcpsr.h
        strngfun.h inherpsr.h memalloc.h modulpsr.h modulutl.h msgpsr.h
        pprint.h prntutil.h router.h classpsr.h)

add_library(clsltpsr OBJECT clsltpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h cstrnchk.h cstrnpsr.h cstrnutl.h default.h memalloc.h
        pprint.h prntutil.h router.h clsltpsr.h)

add_library(commline OBJECT ${COMMLINE_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h
        constant.h argacces.h expressn.h exprnops.h constrct.h userdata.h
        moduldef.h utility.h evaluatn.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h exprnpsr.h scanner.h fileutil.h memalloc.h pprint.h
        prcdrfun.h prcdrpsr.h prntutil.h router.h strngrtr.h sysdep.h
        commline.h)

add_library(conscomp OBJECT conscomp.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrncmp.h
        exprnpsr.h scanner.h memalloc.h modulcmp.h prntutil.h router.h
        sysdep.h dffnxcmp.h dffnxfun.h tmpltcmp.h tmpltdef.h factbld.h
        globlcmp.h globldef.h genrccmp.h genrcfun.h objcmp.h)

add_library(constrct OBJECT constrct.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h commline.h
        cstrcpsr.h strngfun.h exprnpsr.h scanner.h memalloc.h miscfun.h
        modulutl.h prcdrfun.h prcdrpsr.h prntutil.h router.h sysdep.h watch.h)

add_library(constrnt OBJECT constrnt.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h memalloc.h
        router.h scanner.h)

add_library(crstrtgy OBJECT crstrtgy.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h argacces.h memalloc.h pattern.h
        scanner.h reorder.h reteutil.h rulecom.h)

add_library(cstrcbin OBJECT cstrcbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrcbin.h)

add_library(cstrccom OBJECT cstrccom.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h extnfunc.h evaluatn.h expressn.h exprnops.h constrct.h
        userdata.h moduldef.h utility.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h symblcmp.h cstrccom.h objrtmch.h memalloc.h argacces.h
        modulutl.h scanner.h prntutil.h router.h commline.h sysdep.h bload.h
        exprnbin.h symblbin.h cstrcpsr.h strngfun.h)

add_library(cstrcpsr OBJECT cstrcpsr.c setup.h envrnmnt.h entities.h usrsetup.h router.h
        watch.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h prcdrpsr.h
        exprnpsr.h scanner.h memalloc.h modulutl.h modulpsr.h pprint.h
        prntutil.h strngrtr.h sysdep.h cstrcpsr.h strngfun.h)

add_library(cstrnbin OBJECT cstrnbin.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h memalloc.h prntutil.h router.h bload.h utility.h evaluatn.h
        moduldef.h userdata.h insfun.h object.h constrct.h constrnt.h
        expressn.h exprnops.h multifld.h symbol.h match.h network.h ruledef.h
        agenda.h crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h
        objrtmch.h exprnbin.h sysdep.h symblbin.h bsave.h cstrnbin.h)

add_library(cstrnchk OBJECT cstrnchk.c setup.h envrnmnt.h entities.h usrsetup.h
        cstrnutl.h constrnt.h evaluatn.h constant.h extnfunc.h expressn.h
        exprnops.h constrct.h userdata.h moduldef.h utility.h insfun.h
        object.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h prntutil.h
        router.h classcom.h classexm.h inscom.h cstrnchk.h)

add_library(cstrncmp OBJECT cstrncmp.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h conscomp.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h memalloc.h prntutil.h
        router.h sysdep.h cstrncmp.h)

add_library(cstrnops OBJECT cstrnops.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h constrnt.h evaluatn.h cstrnchk.h cstrnutl.h extnfunc.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        insfun.h object.h multifld.h symbol.h match.h network.h ruledef.h
        agenda.h crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h
        memalloc.h router.h scanner.h cstrnops.h)

add_library(cstrnpsr OBJECT cstrnpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h cstrnchk.h constrnt.h evaluatn.h cstrnutl.h expressn.h
        exprnops.h constrct.h userdata.h moduldef.h utility.h insfun.h
        object.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h
        memalloc.h pprint.h prntutil.h router.h scanner.h sysdep.h cstrnpsr.h)

add_library(cstrnutl OBJECT cstrnutl.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h memalloc.h
        router.h scanner.h cstrnutl.h)

add_library(default OBJECT default.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        constrnt.h evaluatn.h cstrnchk.h cstrnutl.h exprnpsr.h extnfunc.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        insfun.h object.h multifld.h symbol.h match.h network.h ruledef.h
        agenda.h crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h
        scanner.h factmngr.h tmpltdef.h factbld.h facthsh.h inscom.h pprint.h
        prntutil.h router.h default.h)

add_library(defins OBJECT defins.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h dfinsbin.h defins.h dfinscmp.h argacces.h classcom.h
        classfun.h scanner.h cstrcpsr.h strngfun.h inspsr.h memalloc.h
        modulpsr.h modulutl.h pprint.h prntutil.h router.h)

add_library(developr OBJECT developr.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h factmngr.h
        tmpltdef.h factbld.h facthsh.h inscom.h modulutl.h scanner.h
        prntutil.h router.h classcom.h classfun.h developr.h)

add_library(dffctbin OBJECT dffctbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h dffctdef.h memalloc.h dffctbin.h cstrcbin.h
        modulbin.h)

add_library(dffctbsc OBJECT dffctbsc.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h dffctdef.h dffctpsr.h factrhs.h factmngr.h tmpltdef.h
        factbld.h facthsh.h scanner.h memalloc.h router.h dffctbin.h
        cstrcbin.h modulbin.h dffctcmp.h dffctbsc.h)

add_library(dffctcmp OBJECT dffctcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h dffctdef.h dffctcmp.h)

add_library(dffctdef OBJECT dffctdef.c setup.h envrnmnt.h entities.h usrsetup.h
        dffctbsc.h dffctdef.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h
        dffctpsr.h memalloc.h bload.h exprnbin.h sysdep.h symblbin.h
        dffctbin.h cstrcbin.h modulbin.h dffctcmp.h)

add_library(dffctpsr OBJECT dffctpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h cstrcpsr.h strngfun.h dffctbsc.h dffctdef.h factrhs.h
        factmngr.h tmpltdef.h factbld.h facthsh.h scanner.h memalloc.h
        modulutl.h pprint.h prntutil.h router.h dffctpsr.h)

add_library(dffnxbin OBJECT dffnxbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrcbin.h memalloc.h modulbin.h dffnxbin.h
        dffnxfun.h)

add_library(dffnxcmp OBJECT dffnxcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h dffnxcmp.h dffnxfun.h)

add_library(dffnxexe OBJECT dffnxexe.c setup.h envrnmnt.h entities.h usrsetup.h
        constrct.h userdata.h moduldef.h utility.h evaluatn.h constant.h
        insfun.h object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h prcdrfun.h prccode.h scanner.h
        prntutil.h proflfun.h router.h watch.h dffnxexe.h dffnxfun.h)

add_library(dffnxfun OBJECT dffnxfun.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h dffnxbin.h dffnxfun.h dffnxcmp.h cstrcpsr.h strngfun.h
        dffnxpsr.h modulpsr.h scanner.h dffnxexe.h watch.h argacces.h
        memalloc.h modulutl.h prntutil.h router.h)

add_library(dffnxpsr OBJECT dffnxpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h genrccom.h genrcfun.h cstrcpsr.h strngfun.h dffnxfun.h
        exprnpsr.h scanner.h memalloc.h modulutl.h pprint.h prccode.h
        prntutil.h router.h dffnxpsr.h)

add_library(dfinsbin OBJECT dfinsbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrcbin.h defins.h memalloc.h modulbin.h
        dfinsbin.h)

add_library(dfinscmp OBJECT dfinscmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h defins.h dfinscmp.h)

add_library(drive OBJECT drive.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h engine.h lgcldpnd.h retract.h
        incrrset.h memalloc.h prntutil.h reteutil.h rulecom.h router.h drive.h)

add_library(emathfun OBJECT emathfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h miscfun.h
        prntutil.h router.h emathfun.h)

add_library(engine OBJECT engine.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h argacces.h commline.h factmngr.h
        tmpltdef.h factbld.h facthsh.h inscom.h memalloc.h modulutl.h
        scanner.h prccode.h prcdrfun.h prntutil.h proflfun.h reteutil.h
        rulecom.h retract.h router.h ruledlt.h sysdep.h watch.h engine.h
        lgcldpnd.h)

add_library(envrnbld OBJECT ${ENVRNBLD_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h
        bmathfun.h evaluatn.h constant.h commline.h emathfun.h engine.h
        lgcldpnd.h match.h network.h ruledef.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h retract.h filecom.h
        iofun.h memalloc.h miscfun.h multifun.h parsefun.h pprint.h prccode.h
        scanner.h prcdrfun.h prdctfun.h prntutil.h proflfun.h router.h
        sortfun.h strngfun.h sysdep.h textpro.h watch.h dffctdef.h genrccom.h
        genrcfun.h dffnxfun.h globldef.h tmpltdef.h factbld.h classini.h
        envrnbld.h)

add_library(envrnmnt OBJECT envrnmnt.c setup.h envrnmnt.h entities.h usrsetup.h
        bmathfun.h evaluatn.h constant.h commline.h emathfun.h engine.h
        lgcldpnd.h match.h network.h ruledef.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h retract.h filecom.h
        iofun.h memalloc.h miscfun.h multifun.h parsefun.h prccode.h scanner.h
        prcdrfun.h prdctfun.h prntutil.h proflfun.h router.h sortfun.h
        strngfun.h sysdep.h textpro.h watch.h dffctdef.h genrccom.h genrcfun.h
        dffnxfun.h globldef.h tmpltdef.h factbld.h classini.h)

add_library(evaluatn OBJECT ${EVALUATN_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h commline.h
        factmngr.h tmpltdef.h factbld.h facthsh.h memalloc.h modulutl.h
        scanner.h router.h prcdrfun.h prntutil.h exprnpsr.h proflfun.h
        sysdep.h dffnxfun.h genrccom.h genrcfun.h inscom.h)

add_library(expressn OBJECT expressn.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h memalloc.h prntutil.h router.h)

add_library(exprnbin OBJECT exprnbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h dffctdef.h memalloc.h genrcbin.h genrcfun.h
        dffnxbin.h dffnxfun.h factmngr.h tmpltdef.h factbld.h facthsh.h
        tmpltbin.h cstrcbin.h modulbin.h globlbin.h globldef.h objbin.h
        inscom.h)

add_library(exprnops OBJECT exprnops.c setup.h envrnmnt.h entities.h usrsetup.h
        cstrnchk.h constrnt.h evaluatn.h constant.h cstrnops.h cstrnutl.h
        extnfunc.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h insfun.h object.h multifld.h symbol.h match.h network.h
        ruledef.h agenda.h crstrtgy.h conscomp.h symblcmp.h cstrccom.h
        objrtmch.h memalloc.h prntutil.h router.h)

add_library(exprnpsr OBJECT exprnpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrnchk.h
        memalloc.h modulutl.h scanner.h pprint.h prcdrfun.h prntutil.h
        router.h strngrtr.h genrccom.h genrcfun.h dffnxfun.h exprnpsr.h)

add_library(extnfunc OBJECT extnfunc.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h factmngr.h tmpltdef.h factbld.h facthsh.h memalloc.h
        router.h inscom.h)

add_library(factbin OBJECT factbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h factmngr.h tmpltdef.h factbld.h facthsh.h
        memalloc.h pattern.h scanner.h reorder.h reteutil.h rulecom.h
        rulebin.h cstrcbin.h modulbin.h factbin.h)

add_library(factbld OBJECT factbld.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h factcmp.h pattern.h scanner.h
        reorder.h factgen.h factlhs.h factmch.h factbld.h factmngr.h
        tmpltdef.h facthsh.h memalloc.h modulutl.h reteutil.h rulecom.h
        router.h)

add_library(factcmp OBJECT factcmp.c setup.h envrnmnt.h entities.h usrsetup.h factbld.h
        network.h match.h ruledef.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h factmngr.h tmpltdef.h
        facthsh.h factcmp.h pattern.h scanner.h reorder.h)

add_library(factcom OBJECT factcom.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h factmngr.h tmpltdef.h factbld.h
        facthsh.h factrhs.h scanner.h pprint.h prntutil.h router.h sysdep.h
        tmpltutl.h factcom.h)

add_library(factfile OBJECT factfile.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h bload.h
        exprnbin.h sysdep.h symblbin.h cstrcpsr.h strngfun.h factmngr.h
        tmpltdef.h factbld.h facthsh.h factrhs.h scanner.h insmngr.h inscom.h
        memalloc.h modulpsr.h modulutl.h prntutil.h router.h strngrtr.h
        tmpltutl.h factfile.h)

add_library(factfun OBJECT factfun.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h prntutil.h router.h sysdep.h
        tmpltutl.h factmngr.h tmpltdef.h factbld.h facthsh.h factfun.h)

add_library(factgen OBJECT factgen.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        constrct.h userdata.h moduldef.h utility.h evaluatn.h insfun.h
        object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h match.h
        network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h exprnpsr.h scanner.h factmch.h
        factbld.h factmngr.h tmpltdef.h facthsh.h factprt.h factrete.h
        memalloc.h pattern.h reorder.h prcdrpsr.h reteutil.h rulecom.h
        router.h sysdep.h tmpltfun.h tmpltlhs.h tmpltutl.h factgen.h)

add_library(facthsh OBJECT facthsh.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        factmngr.h conscomp.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h tmpltdef.h factbld.h
        facthsh.h memalloc.h router.h sysdep.h lgcldpnd.h)

add_library(factlhs OBJECT factlhs.c setup.h envrnmnt.h entities.h usrsetup.h cstrcpsr.h
        strngfun.h modulpsr.h evaluatn.h constant.h moduldef.h userdata.h
        symbol.h scanner.h modulutl.h pattern.h expressn.h exprnops.h
        constrct.h utility.h insfun.h object.h constrnt.h multifld.h match.h
        network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h reorder.h pprint.h prntutil.h
        router.h tmpltdef.h factbld.h tmpltlhs.h tmpltpsr.h tmpltutl.h
        factmngr.h facthsh.h factlhs.h)

add_library(factmch OBJECT factmch.c setup.h envrnmnt.h entities.h usrsetup.h drive.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h engine.h lgcldpnd.h retract.h
        factgen.h reorder.h pattern.h scanner.h factrete.h incrrset.h
        memalloc.h prntutil.h reteutil.h rulecom.h router.h sysdep.h
        tmpltdef.h factbld.h factmch.h factmngr.h facthsh.h)

# --- patched vendored sources (see patches/core-6.4.2/) ------------------------
# CLAUDE.md offers two ways to track a change to vendored CLIPS source: a .patch
# applied only at build time (checked-in source stays pristine), or an
# APPLIED_CHANGES.md entry. This is the first: `core-6.4.2/factmngr.c` on disk is
# byte-identical to upstream, and the patch is the record.
#
# ⚠ THE PATCH IS APPLIED TO A COPY IN THE BUILD TREE, NEVER IN PLACE. Patching
# ${CMAKE_CURRENT_SOURCE_DIR} directly would:
#   * leave a modified vendored .c in `git status`, which is exactly what the
#     .patch mechanism exists to avoid;
#   * not be idempotent -- the second `cmake` run would re-apply to already-patched
#     source and fail (or litter .rej files);
#   * make `patch -R` the only way back to a clean tree.
# So the source is copied to ${CMAKE_CURRENT_BINARY_DIR}/patched-src/ and patched
# there; `make clean` + reconfigure always starts from pristine upstream.
#
# What it fixes: 6.4.2 never frees facts that were retained and then retracted --
# 6.4.1's DeallocateFactData returned FactData(theEnv)->GarbageFacts, and 6.4.2's GC
# rework moved garbage facts onto the garbage frame and deleted that loop without
# replacing it. This is upstream clipspy #73/#72. See patches/README.md for the
# repro, the verification record, and why the instance-side twin is NOT patched.


add_library(factmngr OBJECT factmngr.c setup.h envrnmnt.h entities.h usrsetup.h
        commline.h default.h constrnt.h evaluatn.h constant.h engine.h
        lgcldpnd.h match.h network.h ruledef.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h expressn.h exprnops.h
        multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h retract.h factbin.h factbld.h
        factcmp.h pattern.h scanner.h reorder.h factcom.h factfile.h factfun.h
        factmngr.h tmpltdef.h facthsh.h factmch.h factqury.h factrhs.h
        memalloc.h prntutil.h router.h strngrtr.h sysdep.h tmpltbsc.h
        tmpltfun.h tmpltutl.h watch.h cstrnchk.h)

# ⚠ REQUIRED whenever a source is the patched build-tree copy. CLIPS uses quoted
# includes (#include "setup.h"), which the compiler resolves relative to the
# DIRECTORY OF THE INCLUDING FILE first -- so a source compiled out of
# patched-src/ finds none of its ~50 headers and the build dies on the first one.
# Harmless and correct when the patch is off, so it is set unconditionally rather
# than guarded; the one thing that must not happen is it being conditional on a
# variable someone later renames.
# (include dirs for the patched sources are set in one block below, after
#  every add_library, since target_include_directories requires the target to exist.)

add_library(factprt OBJECT factprt.c setup.h envrnmnt.h entities.h usrsetup.h factgen.h
        reorder.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h pattern.h
        scanner.h prntutil.h router.h factprt.h)

add_library(factqpsr OBJECT factqpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        exprnpsr.h extnfunc.h evaluatn.h constant.h expressn.h exprnops.h
        constrct.h userdata.h moduldef.h utility.h insfun.h object.h
        constrnt.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h scanner.h
        factqury.h factmngr.h tmpltdef.h factbld.h facthsh.h modulutl.h
        prcdrpsr.h pprint.h prntutil.h router.h strngrtr.h factqpsr.h)

add_library(factqury OBJECT factqury.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h memalloc.h
        exprnpsr.h scanner.h modulutl.h tmpltutl.h factmngr.h tmpltdef.h
        factbld.h facthsh.h factqpsr.h prcdrfun.h prntutil.h router.h
        factqury.h)

add_library(factrete OBJECT factrete.c setup.h envrnmnt.h entities.h usrsetup.h drive.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h engine.h lgcldpnd.h retract.h
        factgen.h reorder.h pattern.h scanner.h factmch.h factbld.h factmngr.h
        tmpltdef.h facthsh.h incrrset.h memalloc.h reteutil.h rulecom.h
        router.h factrete.h)

add_library(factrhs OBJECT ${FACTRHS_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h cstrcpsr.h strngfun.h exprnpsr.h scanner.h modulutl.h
        modulpsr.h pattern.h reorder.h pprint.h prntutil.h router.h strngrtr.h
        tmpltpsr.h tmpltdef.h factbld.h tmpltrhs.h tmpltutl.h factmngr.h
        facthsh.h factrhs.h)

add_library(filecom OBJECT filecom.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h bload.h exprnbin.h sysdep.h
        symblbin.h bsave.h commline.h cstrcpsr.h strngfun.h fileutil.h
        memalloc.h router.h filecom.h)

add_library(filertr OBJECT filertr.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        memalloc.h router.h sysdep.h filertr.h)

add_library(fileutil OBJECT fileutil.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h commline.h
        cstrcpsr.h strngfun.h memalloc.h prcdrfun.h pprint.h prntutil.h
        router.h scanner.h strngrtr.h sysdep.h filecom.h fileutil.h)

add_library(generate OBJECT generate.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h globlpsr.h memalloc.h pattern.h reorder.h prntutil.h
        router.h generate.h analysis.h)

add_library(genrcbin OBJECT genrcbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrcbin.h genrccom.h genrcfun.h memalloc.h
        modulbin.h objbin.h router.h genrcbin.h)

add_library(genrccmp OBJECT genrccmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h genrccom.h genrcfun.h
        objcmp.h genrccmp.h)

add_library(genrccom OBJECT genrccom.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h bload.h
        exprnbin.h sysdep.h symblbin.h classcom.h inscom.h cstrcpsr.h
        strngfun.h genrcbin.h genrcfun.h genrccmp.h genrcexe.h genrcpsr.h
        memalloc.h modulpsr.h scanner.h modulutl.h router.h strngrtr.h watch.h
        prntutil.h genrccom.h)

add_library(genrcexe OBJECT genrcexe.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h argacces.h genrccom.h genrcfun.h prcdrfun.h prccode.h
        prntutil.h proflfun.h router.h genrcexe.h)

add_library(genrcfun OBJECT genrcfun.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h classcom.h classfun.h scanner.h argacces.h cstrcpsr.h
        strngfun.h genrccom.h genrcfun.h genrcexe.h memalloc.h modulutl.h
        prccode.h prntutil.h router.h)

add_library(genrcpsr OBJECT genrcpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h dffnxfun.h classfun.h scanner.h classcom.h cstrcpsr.h
        strngfun.h exprnpsr.h genrccom.h genrcfun.h immthpsr.h memalloc.h
        modulutl.h pprint.h prcdrpsr.h prccode.h prntutil.h router.h
        genrcpsr.h)

add_library(globlbin OBJECT globlbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h globlbsc.h globldef.h memalloc.h globlbin.h
        modulbin.h cstrcbin.h)

add_library(globlbsc OBJECT globlbsc.c setup.h envrnmnt.h entities.h usrsetup.h
        constrct.h userdata.h moduldef.h utility.h evaluatn.h constant.h
        insfun.h object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h globlbin.h modulbin.h cstrcbin.h
        globldef.h globlcmp.h globlcom.h watch.h globlbsc.h)

add_library(globlcmp OBJECT globlcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h globldef.h globlcmp.h)

add_library(globlcom OBJECT globlcom.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h globldef.h
        prntutil.h router.h globlcom.h)

add_library(globldef OBJECT globldef.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h globlbin.h modulbin.h cstrcbin.h globldef.h commline.h
        globlbsc.h globlcmp.h globlcom.h globlpsr.h memalloc.h modulpsr.h
        scanner.h modulutl.h prntutil.h router.h strngrtr.h)

add_library(globlpsr OBJECT globlpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h cstrcpsr.h strngfun.h exprnpsr.h scanner.h globlbsc.h
        globldef.h memalloc.h modulpsr.h modulutl.h pprint.h prntutil.h
        router.h watch.h globlpsr.h)

add_library(immthpsr OBJECT immthpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h cstrnutl.h exprnpsr.h genrcpsr.h genrcfun.h memalloc.h
        prccode.h immthpsr.h)

add_library(incrrset OBJECT incrrset.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h argacces.h drive.h engine.h
        lgcldpnd.h retract.h pattern.h scanner.h reorder.h router.h reteutil.h
        rulecom.h incrrset.h)

add_library(inherpsr OBJECT inherpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h memalloc.h modulutl.h pprint.h prntutil.h router.h
        inherpsr.h)

add_library(inscom OBJECT inscom.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h classcom.h classfun.h scanner.h
        classinf.h commline.h exprnpsr.h insfile.h insmngr.h inscom.h
        insmoddp.h insmult.h inspsr.h lgcldpnd.h memalloc.h msgcom.h msgpass.h
        msgfun.h prntutil.h router.h strngrtr.h sysdep.h)

add_library(insfile OBJECT insfile.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h classcom.h classfun.h scanner.h
        memalloc.h factmngr.h tmpltdef.h factbld.h facthsh.h inscom.h
        insmngr.h inspsr.h prntutil.h router.h strngrtr.h symblbin.h sysdep.h
        insfile.h)

add_library(insfun OBJECT insfun.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h classcom.h classfun.h scanner.h
        cstrnchk.h drive.h engine.h lgcldpnd.h retract.h inscom.h insmngr.h
        memalloc.h modulutl.h msgcom.h msgpass.h msgfun.h prccode.h prntutil.h
        router.h)

add_library(insmngr OBJECT insmngr.c setup.h envrnmnt.h entities.h usrsetup.h network.h
        match.h ruledef.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h drive.h lgcldpnd.h
        objrtfnx.h classcom.h classfun.h scanner.h cstrnchk.h engine.h
        retract.h memalloc.h miscfun.h modulutl.h msgcom.h msgpass.h msgfun.h
        prccode.h prntutil.h router.h sysdep.h insmngr.h inscom.h watch.h)

add_library(insmoddp OBJECT insmoddp.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h inscom.h
        insmngr.h inspsr.h memalloc.h miscfun.h msgcom.h msgpass.h msgfun.h
        prccode.h scanner.h prntutil.h router.h insmoddp.h)

add_library(insmult OBJECT insmult.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h msgfun.h msgpass.h multifun.h
        prntutil.h router.h insmult.h)

add_library(inspsr OBJECT inspsr.c setup.h envrnmnt.h entities.h usrsetup.h classcom.h
        cstrccom.h moduldef.h userdata.h constrct.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h scanner.h
        classinf.h exprnpsr.h pprint.h prntutil.h router.h inspsr.h)

add_library(insquery OBJECT insquery.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h classcom.h
        classfun.h scanner.h exprnpsr.h insmngr.h inscom.h insqypsr.h
        memalloc.h prcdrfun.h prntutil.h router.h insquery.h)

add_library(insqypsr OBJECT insqypsr.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h exprnpsr.h
        scanner.h insquery.h prcdrpsr.h pprint.h prntutil.h router.h
        strngrtr.h insqypsr.h)

add_library(iofun OBJECT iofun.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h commline.h exprnpsr.h scanner.h
        filertr.h memalloc.h miscfun.h pprint.h prcdrfun.h prntutil.h router.h
        strngrtr.h sysdep.h iofun.h)

add_library(lgcldpnd OBJECT lgcldpnd.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h engine.h
        lgcldpnd.h retract.h factmngr.h tmpltdef.h factbld.h facthsh.h
        memalloc.h pattern.h scanner.h reorder.h reteutil.h rulecom.h router.h)

add_library(main OBJECT main.c clips.h setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h memalloc.h
        cstrcpsr.h strngfun.h fileutil.h envrnbld.h commline.h prntutil.h
        router.h filertr.h strngrtr.h iofun.h sysdep.h bmathfun.h exprnpsr.h
        scanner.h miscfun.h watch.h modulbsc.h bload.h exprnbin.h symblbin.h
        bsave.h rulebsc.h engine.h lgcldpnd.h retract.h drive.h incrrset.h
        rulecom.h dffctdef.h dffctbsc.h tmpltdef.h factbld.h tmpltbsc.h
        tmpltfun.h factmngr.h facthsh.h factcom.h factfile.h factfun.h
        globldef.h globlbsc.h globlcom.h dffnxfun.h genrccom.h genrcfun.h
        classcom.h classexm.h classfun.h classinf.h classini.h classpsr.h
        defins.h inscom.h insfile.h insmngr.h msgcom.h msgpass.h)

add_library(memalloc OBJECT memalloc.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h memalloc.h prntutil.h router.h utility.h evaluatn.h
        moduldef.h userdata.h insfun.h object.h constrct.h constrnt.h
        expressn.h exprnops.h multifld.h symbol.h match.h network.h ruledef.h
        agenda.h crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h
        objrtmch.h)

add_library(miscfun OBJECT ${MISCFUN_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h exprnpsr.h scanner.h memalloc.h
        prntutil.h router.h sysdep.h dffnxfun.h factfun.h factmngr.h
        tmpltdef.h factbld.h facthsh.h tmpltutl.h miscfun.h)

add_library(modulbin OBJECT modulbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrcbin.h memalloc.h modulbin.h)

add_library(modulbsc OBJECT modulbsc.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h bload.h
        exprnbin.h sysdep.h symblbin.h modulbin.h cstrcbin.h modulcmp.h
        prntutil.h router.h modulbsc.h)

add_library(modulcmp OBJECT modulcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h sysdep.h modulcmp.h)

add_library(moduldef OBJECT moduldef.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h bload.h
        exprnbin.h sysdep.h symblbin.h modulbin.h cstrcbin.h memalloc.h
        modulbsc.h modulcmp.h modulpsr.h scanner.h prntutil.h router.h)

add_library(modulpsr OBJECT modulpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h memalloc.h modulutl.h scanner.h pprint.h prntutil.h
        router.h bload.h exprnbin.h sysdep.h symblbin.h modulpsr.h)

add_library(modulutl OBJECT modulutl.c setup.h envrnmnt.h entities.h usrsetup.h
        cstrcpsr.h strngfun.h memalloc.h modulpsr.h evaluatn.h constant.h
        moduldef.h userdata.h symbol.h scanner.h pprint.h prntutil.h router.h
        sysdep.h watch.h expressn.h exprnops.h constrct.h utility.h insfun.h
        object.h constrnt.h multifld.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h
        modulutl.h)

add_library(msgcom OBJECT msgcom.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h bload.h exprnbin.h sysdep.h
        symblbin.h classcom.h classfun.h scanner.h classinf.h msgpsr.h
        insmoddp.h msgfun.h msgpass.h memalloc.h prccode.h prntutil.h router.h
        watch.h msgcom.h)

add_library(msgfun OBJECT msgfun.c setup.h envrnmnt.h entities.h usrsetup.h classcom.h
        cstrccom.h moduldef.h userdata.h constrct.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h scanner.h
        inscom.h memalloc.h msgcom.h msgpass.h prccode.h prntutil.h router.h
        msgfun.h)

add_library(msgpass OBJECT msgpass.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h classcom.h classfun.h scanner.h
        commline.h exprnpsr.h inscom.h memalloc.h msgcom.h msgpass.h msgfun.h
        prccode.h prcdrfun.h prntutil.h proflfun.h router.h strngfun.h)

add_library(msgpsr OBJECT msgpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h classcom.h classfun.h scanner.h cstrcpsr.h strngfun.h
        cstrnchk.h exprnpsr.h memalloc.h modulutl.h msgcom.h msgpass.h
        msgfun.h pprint.h prccode.h prntutil.h router.h strngrtr.h msgpsr.h)

add_library(multifld OBJECT multifld.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h evaluatn.h exprnops.h expressn.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h memalloc.h scanner.h prntutil.h
        router.h strngrtr.h)

add_library(multifun OBJECT multifun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h memalloc.h multifun.h pprint.h prcdrpsr.h prcdrfun.h
        prntutil.h router.h)

add_library(objbin OBJECT objbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h classcom.h classfun.h scanner.h classini.h
        cstrcbin.h cstrnbin.h memalloc.h modulbin.h msgcom.h msgpass.h
        msgfun.h prntutil.h router.h objrtbin.h objbin.h)

add_library(objcmp OBJECT objcmp.c setup.h envrnmnt.h entities.h usrsetup.h conscomp.h
        constrct.h userdata.h moduldef.h utility.h evaluatn.h constant.h
        insfun.h object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h cstrccom.h objrtmch.h
        extnfunc.h symblcmp.h classcom.h classfun.h scanner.h classini.h
        cstrncmp.h objrtfnx.h sysdep.h objrtcmp.h objcmp.h)

add_library(objrtbin OBJECT objrtbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h classfun.h scanner.h classcom.h memalloc.h
        pattern.h reorder.h reteutil.h rulecom.h rulebin.h cstrcbin.h
        modulbin.h objrtbin.h)

add_library(objrtbld OBJECT objrtbld.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h cstrnutl.h cstrnchk.h cstrnops.h drive.h inscom.h insmngr.h
        memalloc.h pattern.h reorder.h prntutil.h reteutil.h rulecom.h
        rulepsr.h exprnpsr.h objrtgen.h objrtfnx.h pprint.h router.h
        objrtbin.h objrtcmp.h objrtbld.h)

add_library(objrtcmp OBJECT objrtcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h classcom.h objrtfnx.h
        pattern.h scanner.h reorder.h sysdep.h objrtcmp.h)

add_library(objrtfnx OBJECT objrtfnx.c setup.h envrnmnt.h entities.h usrsetup.h
        classcom.h cstrccom.h moduldef.h userdata.h constrct.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h objrtmch.h classfun.h
        scanner.h bload.h exprnbin.h sysdep.h symblbin.h drive.h engine.h
        lgcldpnd.h retract.h memalloc.h prntutil.h reteutil.h rulecom.h
        router.h objrtfnx.h)

add_library(objrtgen OBJECT objrtgen.c setup.h envrnmnt.h entities.h usrsetup.h
        classfun.h object.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h scanner.h
        classcom.h objrtfnx.h objrtgen.h reorder.h pattern.h)

add_library(objrtmch OBJECT objrtmch.c setup.h envrnmnt.h entities.h usrsetup.h
        classfun.h object.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h scanner.h
        classcom.h memalloc.h drive.h engine.h lgcldpnd.h retract.h incrrset.h
        objrtfnx.h prntutil.h reteutil.h rulecom.h ruledlt.h reorder.h
        pattern.h router.h insmngr.h inscom.h)

add_library(parsefun OBJECT parsefun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h exprnpsr.h scanner.h memalloc.h pprint.h prcdrpsr.h
        prntutil.h router.h strngrtr.h parsefun.h)

add_library(pattern OBJECT pattern.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        constrnt.h evaluatn.h cstrnchk.h cstrnutl.h exprnpsr.h extnfunc.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        insfun.h object.h multifld.h symbol.h match.h network.h ruledef.h
        agenda.h crstrtgy.h conscomp.h symblcmp.h cstrccom.h objrtmch.h
        scanner.h memalloc.h pprint.h prntutil.h reteutil.h rulecom.h router.h
        rulecmp.h pattern.h reorder.h)

add_library(pprint OBJECT pprint.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        memalloc.h sysdep.h utility.h evaluatn.h moduldef.h userdata.h
        insfun.h object.h constrct.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h pprint.h)

add_library(prccode OBJECT prccode.c setup.h envrnmnt.h entities.h usrsetup.h memalloc.h
        constant.h globlpsr.h expressn.h exprnops.h constrct.h userdata.h
        moduldef.h utility.h evaluatn.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h pprint.h prcdrpsr.h prntutil.h router.h prccode.h)

add_library(prcdrfun OBJECT prcdrfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrnchk.h
        cstrnops.h exprnpsr.h scanner.h memalloc.h prcdrpsr.h router.h
        prcdrfun.h globldef.h)

add_library(prcdrpsr OBJECT prcdrpsr.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrnchk.h
        cstrnops.h cstrnutl.h exprnpsr.h scanner.h memalloc.h modulutl.h
        pprint.h prntutil.h router.h prcdrpsr.h globldef.h globlpsr.h)

add_library(prdctfun OBJECT prdctfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnpsr.h
        scanner.h router.h prdctfun.h)

add_library(prntutil OBJECT prntutil.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h factmngr.h tmpltdef.h factbld.h facthsh.h inscom.h
        insmngr.h memalloc.h multifun.h router.h scanner.h strngrtr.h sysdep.h
        prntutil.h)

add_library(proflfun OBJECT proflfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h classcom.h
        dffnxfun.h genrccom.h genrcfun.h memalloc.h msgcom.h msgpass.h
        router.h sysdep.h proflfun.h)

add_library(reorder OBJECT reorder.c setup.h envrnmnt.h entities.h usrsetup.h cstrnutl.h
        constrnt.h evaluatn.h constant.h extnfunc.h expressn.h exprnops.h
        constrct.h userdata.h moduldef.h utility.h insfun.h object.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h symblcmp.h cstrccom.h objrtmch.h memalloc.h pattern.h
        scanner.h reorder.h prntutil.h router.h rulelhs.h)

add_library(reteutil OBJECT reteutil.c setup.h envrnmnt.h entities.h usrsetup.h drive.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h engine.h lgcldpnd.h retract.h
        incrrset.h memalloc.h pattern.h scanner.h reorder.h prntutil.h
        router.h rulecom.h reteutil.h)

add_library(retract OBJECT retract.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h argacces.h drive.h engine.h
        lgcldpnd.h retract.h memalloc.h prntutil.h reteutil.h rulecom.h
        router.h)

add_library(router OBJECT router.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h filertr.h memalloc.h prntutil.h
        scanner.h strngrtr.h sysdep.h router.h)

add_library(rulebin OBJECT rulebin.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h bload.h exprnbin.h sysdep.h
        symblbin.h bsave.h engine.h lgcldpnd.h retract.h memalloc.h pattern.h
        scanner.h reorder.h reteutil.h rulecom.h rulebsc.h rulebin.h
        cstrcbin.h modulbin.h)

add_library(rulebld OBJECT rulebld.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        constrct.h userdata.h moduldef.h utility.h evaluatn.h insfun.h
        object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h match.h
        network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h drive.h incrrset.h memalloc.h
        pattern.h scanner.h reorder.h prntutil.h reteutil.h rulecom.h router.h
        rulebld.h rulepsr.h watch.h)

add_library(rulebsc OBJECT rulebsc.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h drive.h engine.h lgcldpnd.h retract.h
        reteutil.h rulecom.h router.h watch.h rulebin.h cstrcbin.h modulbin.h
        rulecmp.h rulebsc.h)

add_library(rulecmp OBJECT rulecmp.c setup.h envrnmnt.h entities.h usrsetup.h factbld.h
        network.h match.h ruledef.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h objrtmch.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h pattern.h scanner.h
        reorder.h reteutil.h rulecom.h rulecmp.h)

add_library(rulecom OBJECT rulecom.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h engine.h lgcldpnd.h retract.h
        incrrset.h memalloc.h pattern.h scanner.h reorder.h prntutil.h
        reteutil.h rulecom.h router.h ruledlt.h sysdep.h watch.h rulebin.h
        cstrcbin.h modulbin.h)

add_library(rulecstr OBJECT rulecstr.c setup.h envrnmnt.h entities.h usrsetup.h
        analysis.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h reorder.h
        pattern.h scanner.h cstrnchk.h cstrnops.h cstrnutl.h prcdrpsr.h
        prntutil.h router.h rulepsr.h rulecstr.h)

add_library(ruledef OBJECT ruledef.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h drive.h engine.h lgcldpnd.h retract.h
        memalloc.h pattern.h scanner.h reorder.h reteutil.h rulecom.h
        rulebsc.h rulepsr.h ruledlt.h bload.h exprnbin.h sysdep.h symblbin.h
        rulebin.h cstrcbin.h modulbin.h rulecmp.h)

add_library(ruledlt OBJECT ruledlt.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h bload.h exprnbin.h sysdep.h
        symblbin.h drive.h engine.h lgcldpnd.h retract.h memalloc.h pattern.h
        scanner.h reorder.h reteutil.h rulecom.h ruledlt.h)

add_library(rulelhs OBJECT rulelhs.c setup.h envrnmnt.h entities.h usrsetup.h agenda.h
        ruledef.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h objrtmch.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h crstrtgy.h argacces.h cstrnchk.h exprnpsr.h
        scanner.h memalloc.h pattern.h reorder.h pprint.h prntutil.h router.h
        rulelhs.h)

add_library(rulepsr OBJECT rulepsr.c setup.h envrnmnt.h entities.h usrsetup.h analysis.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h reorder.h pattern.h scanner.h
        cstrcpsr.h strngfun.h cstrnchk.h cstrnops.h engine.h lgcldpnd.h
        retract.h exprnpsr.h incrrset.h memalloc.h modulutl.h prccode.h
        prcdrpsr.h pprint.h prntutil.h router.h rulebld.h rulebsc.h rulecstr.h
        ruledlt.h rulelhs.h watch.h tmpltfun.h factmngr.h tmpltdef.h factbld.h
        facthsh.h bload.h exprnbin.h sysdep.h symblbin.h rulepsr.h)

add_library(scanner OBJECT scanner.c setup.h envrnmnt.h entities.h usrsetup.h constant.h
        memalloc.h pprint.h prntutil.h router.h symbol.h sysdep.h utility.h
        evaluatn.h moduldef.h userdata.h insfun.h object.h constrct.h
        constrnt.h expressn.h exprnops.h multifld.h match.h network.h
        ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h symblcmp.h
        cstrccom.h objrtmch.h scanner.h)

add_library(sortfun OBJECT ${SORTFUN_SOURCE} setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h dffnxfun.h memalloc.h sysdep.h
        sortfun.h)

add_library(strngfun OBJECT strngfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h commline.h
        cstrcpsr.h strngfun.h engine.h lgcldpnd.h retract.h exprnpsr.h
        scanner.h memalloc.h miscfun.h prcdrpsr.h pprint.h prntutil.h router.h
        strngrtr.h sysdep.h drive.h)

add_library(strngrtr OBJECT strngrtr.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h memalloc.h prntutil.h router.h sysdep.h strngrtr.h
        utility.h evaluatn.h moduldef.h userdata.h insfun.h object.h
        constrct.h constrnt.h expressn.h exprnops.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h)

add_library(symblbin OBJECT symblbin.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h bload.h
        exprnbin.h sysdep.h symblbin.h bsave.h cstrnbin.h exprnpsr.h scanner.h
        memalloc.h router.h)

add_library(symblcmp OBJECT symblcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrncmp.h
        exprnpsr.h scanner.h memalloc.h prntutil.h router.h sysdep.h)

add_library(symbol OBJECT symbol.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h memalloc.h prntutil.h router.h
        sysdep.h)

add_library(sysdep OBJECT sysdep.c setup.h envrnmnt.h entities.h usrsetup.h memalloc.h
        sysdep.h)

add_library(textpro OBJECT textpro.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h commline.h memalloc.h prntutil.h
        router.h sysdep.h textpro.h)

add_library(tmpltbin OBJECT tmpltbin.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h bsave.h cstrnbin.h factbin.h factbld.h factmngr.h
        tmpltdef.h facthsh.h memalloc.h tmpltpsr.h tmpltutl.h tmpltbin.h
        cstrcbin.h modulbin.h)

add_library(tmpltbsc OBJECT tmpltbsc.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrcpsr.h
        strngfun.h factrhs.h factmngr.h tmpltdef.h factbld.h facthsh.h
        scanner.h memalloc.h router.h tmpltbin.h cstrcbin.h modulbin.h
        tmpltcmp.h tmpltpsr.h tmpltutl.h tmpltbsc.h)

add_library(tmpltcmp OBJECT tmpltcmp.c setup.h envrnmnt.h entities.h usrsetup.h
        conscomp.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        cstrccom.h objrtmch.h extnfunc.h symblcmp.h cstrncmp.h factcmp.h
        pattern.h scanner.h reorder.h tmpltdef.h factbld.h tmpltcmp.h)

add_library(tmpltdef OBJECT tmpltdef.c setup.h envrnmnt.h entities.h usrsetup.h
        cstrccom.h moduldef.h userdata.h constrct.h utility.h evaluatn.h
        constant.h insfun.h object.h constrnt.h expressn.h exprnops.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h objrtmch.h cstrnchk.h memalloc.h
        modulpsr.h scanner.h modulutl.h pattern.h reorder.h router.h
        tmpltbsc.h tmpltdef.h factbld.h tmpltfun.h factmngr.h facthsh.h
        tmpltpsr.h tmpltutl.h bload.h exprnbin.h sysdep.h symblbin.h
        tmpltbin.h cstrcbin.h modulbin.h tmpltcmp.h)

add_library(tmpltfun OBJECT tmpltfun.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h commline.h
        cstrnchk.h default.h exprnpsr.h scanner.h factmngr.h tmpltdef.h
        factbld.h facthsh.h factrhs.h memalloc.h modulutl.h pprint.h
        prcdrpsr.h prntutil.h reorder.h pattern.h router.h sysdep.h tmpltlhs.h
        tmpltrhs.h tmpltutl.h tmpltfun.h)

add_library(tmpltlhs OBJECT tmpltlhs.c setup.h envrnmnt.h entities.h usrsetup.h
        constant.h constrct.h userdata.h moduldef.h utility.h evaluatn.h
        insfun.h object.h constrnt.h expressn.h exprnops.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h exprnpsr.h scanner.h factrhs.h
        factmngr.h tmpltdef.h factbld.h facthsh.h memalloc.h modulutl.h
        pattern.h reorder.h pprint.h prntutil.h router.h tmpltutl.h tmpltlhs.h)

add_library(tmpltpsr OBJECT tmpltpsr.c setup.h envrnmnt.h entities.h usrsetup.h bload.h
        utility.h evaluatn.h constant.h moduldef.h userdata.h insfun.h
        object.h constrct.h constrnt.h expressn.h exprnops.h multifld.h
        symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h
        extnfunc.h symblcmp.h cstrccom.h objrtmch.h exprnbin.h sysdep.h
        symblbin.h cstrcpsr.h strngfun.h cstrnchk.h cstrnpsr.h cstrnutl.h
        default.h exprnpsr.h scanner.h factmngr.h tmpltdef.h factbld.h
        facthsh.h memalloc.h modulutl.h pattern.h reorder.h pprint.h
        prntutil.h router.h tmpltbsc.h watch.h tmpltpsr.h)

add_library(tmpltrhs OBJECT tmpltrhs.c setup.h envrnmnt.h entities.h usrsetup.h default.h
        constrnt.h evaluatn.h constant.h extnfunc.h expressn.h exprnops.h
        constrct.h userdata.h moduldef.h utility.h insfun.h object.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h symblcmp.h cstrccom.h objrtmch.h factrhs.h factmngr.h
        tmpltdef.h factbld.h facthsh.h scanner.h memalloc.h modulutl.h
        pprint.h prntutil.h router.h tmpltfun.h tmpltlhs.h tmpltutl.h
        tmpltrhs.h)

add_library(tmpltutl OBJECT tmpltutl.c setup.h envrnmnt.h entities.h usrsetup.h
        argacces.h expressn.h exprnops.h constrct.h userdata.h moduldef.h
        utility.h evaluatn.h constant.h insfun.h object.h constrnt.h
        multifld.h symbol.h match.h network.h ruledef.h agenda.h crstrtgy.h
        conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h cstrnchk.h
        memalloc.h modulutl.h scanner.h prntutil.h router.h sysdep.h
        tmpltbsc.h tmpltdef.h factbld.h tmpltfun.h factmngr.h facthsh.h
        tmpltpsr.h watch.h tmpltutl.h)

add_library(userdata OBJECT userdata.c setup.h envrnmnt.h entities.h usrsetup.h
        userdata.h)

add_library(userfunctions OBJECT userfunctions.c clips.h setup.h envrnmnt.h entities.h
        usrsetup.h argacces.h expressn.h exprnops.h constrct.h userdata.h
        moduldef.h utility.h evaluatn.h constant.h insfun.h object.h
        constrnt.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h conscomp.h extnfunc.h symblcmp.h cstrccom.h objrtmch.h
        memalloc.h cstrcpsr.h strngfun.h fileutil.h envrnbld.h commline.h
        prntutil.h router.h filertr.h strngrtr.h iofun.h sysdep.h bmathfun.h
        exprnpsr.h scanner.h miscfun.h watch.h modulbsc.h bload.h exprnbin.h
        symblbin.h bsave.h rulebsc.h engine.h lgcldpnd.h retract.h drive.h
        incrrset.h rulecom.h dffctdef.h dffctbsc.h tmpltdef.h factbld.h
        tmpltbsc.h tmpltfun.h factmngr.h facthsh.h factcom.h factfile.h
        factfun.h globldef.h globlbsc.h globlcom.h dffnxfun.h genrccom.h
        genrcfun.h classcom.h classexm.h classfun.h classinf.h classini.h
        classpsr.h defins.h inscom.h insfile.h insmngr.h msgcom.h msgpass.h)

add_library(utility OBJECT utility.c setup.h envrnmnt.h entities.h usrsetup.h commline.h
        evaluatn.h constant.h factmngr.h conscomp.h constrct.h userdata.h
        moduldef.h utility.h insfun.h object.h constrnt.h expressn.h
        exprnops.h multifld.h symbol.h match.h network.h ruledef.h agenda.h
        crstrtgy.h cstrccom.h objrtmch.h extnfunc.h symblcmp.h tmpltdef.h
        factbld.h facthsh.h memalloc.h prntutil.h router.h sysdep.h)

add_library(watch OBJECT watch.c setup.h envrnmnt.h entities.h usrsetup.h argacces.h
        expressn.h exprnops.h constrct.h userdata.h moduldef.h utility.h
        evaluatn.h constant.h insfun.h object.h constrnt.h multifld.h symbol.h
        match.h network.h ruledef.h agenda.h crstrtgy.h conscomp.h extnfunc.h
        symblcmp.h cstrccom.h objrtmch.h memalloc.h router.h watch.h)

# --- include dirs for sources compiled from patched-src ------------------------
# ⚠ MUST BE AFTER every add_library() above: target_include_directories requires the
# target to already exist, and CMake reports "not built by this project" otherwise.
# (Learned twice: once for commline, once for miscfun.)
#
# CLIPS uses quoted includes, which the compiler resolves relative to the including
# FILE's directory first. A source compiled out of ${PATCHED_SRC_DIR} therefore finds
# none of its headers without this. Harmless when patch-642=OFF, so it is set
# unconditionally rather than guarded.
foreach (_patched_target envrnbld commline miscfun sortfun factrhs evaluatn)
	target_include_directories(${_patched_target} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
endforeach ()

# public headers to install (all CLIPS headers; clips.h transitively includes the rest)
file(GLOB HEADER_FILES "${CMAKE_CURRENT_SOURCE_DIR}/*.h")

if(WIN32)

    # ⚠ A static-cli configure builds NO shared library -- it is a different artifact
    # for a different audience, and with /MT in force a clips.dll here would carry its
    # own CRT heap anyway. clips-static remains only as the intermediate clipscli links.
    if(NOT static-cli)
        add_library(clips SHARED )
        target_link_libraries(clips ${OBJNAMES})
    endif()
    add_library(clips-static ${OBJNAMES})
    target_link_libraries(clips-static ${OBJNAMES})
    add_executable(clipscli)
    if(static-cli)
        # /MT comes from CMAKE_MSVC_RUNTIME_LIBRARY at the top of this file -- it has
        # to be set before the OBJECT libraries exist. The per-target property that
        # used to sit here governed nothing; see the note up there.
        target_link_libraries(clipscli main clips-static)
    else()
        target_link_libraries(clipscli main clips)
    endif()
    # --- what a static-cli build SHIPS -------------------------------------------
    # ⚠ static-cli means ONE ARTIFACT: a self-contained interpreter that can be
    # dropped anywhere with no dependencies. Not a library, not headers, not a DLL --
    # just the executable. It is an uncommon build and exists for exactly that.
    # So the install set is the CLI and nothing else; a consumer who wants libs or
    # headers wants the DYNAMIC configure, which installs all of them as before.
    #
    # (The test and runtime-loader targets still BUILD in this configure -- they link
    # `clips` and ctest needs them -- they are simply never installed. "Nothing else
    # shipped" is about the install/package set, which is what ends up in the zip.)
    #
    # ⚠ On Windows there is a second reason not to ship the DLL from here: the /MT set
    # at the top of this file applies to EVERY target in this configure, `clips`
    # included (it links the same objects as clips-static). A DLL with a statically
    # linked CRT has its own heap and CRT state, so memory allocated inside clips.dll
    # and freed by the caller corrupts the heap. The published DLL comes from the
    # dynamic configure, which is /MD.
    if(static-cli)
        install(TARGETS clipscli RUNTIME DESTINATION bin)
        # The deliverable is the binary plus the licences it is distributed under.
        # CLIPS itself is public domain (LICENSE-core); LICENSE is this project's.
        # clipspy's BSD-3 licence is deliberately NOT here -- no clipspy in this build.
        install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE"
                      "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE-core"
                DESTINATION .)
    else()
        install(FILES ${HEADER_FILES} DESTINATION include/clips-642)
        install(TARGETS clipscli clips clips-static
                RUNTIME DESTINATION bin
                LIBRARY DESTINATION lib
                ARCHIVE DESTINATION lib/static)
    endif()

else()

    # ⚠ No shared library in a static-cli configure -- see the WIN32 branch above.
    if(NOT static-cli)
        add_library(clips SHARED )
        target_link_libraries(clips ${OBJNAMES})
    endif()
    add_library(clips-static ${OBJNAMES})
    target_link_libraries(clips-static ${OBJNAMES} )
    # `-s` (strip symbols at link) is obsolete on Apple's linker -- it emits
    # "ld: warning: -s is obsolete" and ignores the flag. Keep it for GNU ld (ELF),
    # skip it on APPLE. (The static-cli branch below still passes it, but that path
    # is unreachable on macOS: -static has no static libc there, so mac is
    # dynamic-only.)
    if (NOT APPLE)
        if(NOT static-cli)
            set_target_properties(clips PROPERTIES LINK_FLAGS_RELEASE -s)
        endif()
        set_target_properties(clips-static PROPERTIES LINK_FLAGS_RELEASE -s)
    endif()
    if(NOT static-cli)
        target_link_libraries(clips m)
    endif()
    target_link_libraries(clips-static m)
    if(static-cli)
        set(CMAKE_FIND_LIBRARY_SUFFIXES ".a")
        set(BUILD_SHARED_LIBS OFF)
        set(CMAKE_EXE_LINKER_FLAGS "-static -s")
        add_executable(clipscli)
        target_link_libraries(clipscli main clips-static)
    else()
        if (NOT APPLE)   # -s is obsolete on Apple's linker (see above)
            set(CMAKE_EXE_LINKER_FLAGS "-s")
        endif()
        add_executable(clipscli)
        target_link_libraries(clipscli main clips )
        target_compile_options(clipscli PUBLIC "-fpic")
    endif()
    # --- what a static-cli build SHIPS -------------------------------------------
    # ⚠ static-cli means ONE ARTIFACT: a self-contained interpreter that can be
    # dropped anywhere with no dependencies. Not a library, not headers, not a DLL --
    # just the executable. It is an uncommon build and exists for exactly that.
    # So the install set is the CLI and nothing else; a consumer who wants libs or
    # headers wants the DYNAMIC configure, which installs all of them as before.
    #
    # (The test and runtime-loader targets still BUILD in this configure -- they link
    # `clips` and ctest needs them -- they are simply never installed. "Nothing else
    # shipped" is about the install/package set, which is what ends up in the zip.)
    if(static-cli)
        install(TARGETS clipscli RUNTIME DESTINATION bin)
        # The deliverable is the binary plus the licences it is distributed under.
        # CLIPS itself is public domain (LICENSE-core); LICENSE is this project's.
        # clipspy's BSD-3 licence is deliberately NOT here -- no clipspy in this build.
        install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE"
                      "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE-core"
                DESTINATION .)
    else()
        install(FILES ${HEADER_FILES} DESTINATION include/clips-642)
        install(TARGETS clipscli clips clips-static
                RUNTIME DESTINATION bin
                LIBRARY DESTINATION lib
                ARCHIVE DESTINATION lib/static)
    endif()
endif()

# --- shared-library versioning: give libclips a SONAME -------------------------
# Without this, libclips installs as a bare libclips.so / .dylib with no soname, so
# EVERY core version installs to the same filename and the last `cmake --install`
# silently wins. That is what let a clipspy wheel compile against 6.4.2 headers and
# then import a 6.4.1 library with no diagnostic at all.
#
# ⚠ SOVERSION IS THE FULL 6.4.2, NOT "6", and that is deliberate. The conventional
# choice would be SOVERSION 6 -- but 6.4.1 and 6.4.2 are NOT ABI-compatible: 6.4.2
# removed FactData::GarbageFacts and InstanceData::InstanceGarbageList and grew
# struct garbageFrame (see utility.h / factmngr.h / inscom.h). Declaring them both
# "libclips.so.6" would keep exactly the collision this is meant to end. One soname
# per release is the honest description of a tree that vendors each release
# side-by-side; the cost is that consumers relink on a core bump, which this repo
# does anyway.
#
# Windows is excluded: CMake does not version DLL filenames, so clips.dll is
# unaffected either way, and stating it here keeps the intent explicit.
#
# Mirrors what runtime-loader already does for libdispatcher.
# `if(TARGET clips)` rather than `if(NOT static-cli)`: a static-cli configure never
# creates the shared library, and keying on the target's existence states that
# directly instead of restating the condition that caused it.
if(NOT WIN32 AND TARGET clips)
    set_target_properties(clips PROPERTIES VERSION 6.4.2 SOVERSION 6.4.2)
endif()

# --- install rpath: make the INSTALLED clipscli actually runnable --------------
# PRE-EXISTING DEFECT, not caused by the SOVERSION line above (verified against a
# pre-SOVERSION install): libclips's install-name is @rpath/... (CMake's default on
# Mach-O), CMake strips build-tree rpaths on install and adds nothing, so the
# installed clipscli has NO LC_RPATH and dies at startup with
#   dyld: Library not loaded: @rpath/libclips.6.4.2.dylib ... no LC_RPATH's found
# The macOS release zip has therefore been shipping a CLI that cannot run, while
# runtime-clips -- installed into the same bin/ -- works, because runtime-loader's
# CMakeLists already sets this. Same two lines, same reasoning.
#
# Relative (@loader_path / $ORIGIN) keeps the install relocatable across prefixes:
# clipscli lives in bin/, libclips in lib/. Windows has no rpath (DLLs are found
# beside the exe or via PATH), so skip it there.
#
# Only affects the dynamic build; the static-cli configuration links libclips in.
if (APPLE)
    set_target_properties(clipscli PROPERTIES INSTALL_RPATH "@loader_path/../lib")
elseif (NOT WIN32)
    set_target_properties(clipscli PROPERTIES INSTALL_RPATH "$ORIGIN/../lib")
endif ()


