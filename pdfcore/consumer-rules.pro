# Applied to any app that minifies with R8 and depends on :pdfcore.
# tesseract4android 4.9.0 ships no consumer rules. Its native libraries look up Java classes,
# fields (native handles) and the progress callback (TessBaseAPI.onProgressValues) by name
# through JNI, so the Java wrappers must keep their names and members.
-keep class com.googlecode.tesseract.android.** { *; }
-keep class com.googlecode.leptonica.android.** { *; }
-keep class cz.adaptech.tesseract4android.** { *; }
