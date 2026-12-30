package com.tagtrail

import android.app.Application
import com.tagtrail.core.TagTrailController
import com.tagtrail.data.TagTrailContainer
import org.maplibre.android.MapLibre

class TagTrailApplication : Application() {
    val controller: TagTrailController by lazy {
        TagTrailContainer.create(applicationContext)
    }

    override fun onCreate() {
        super.onCreate()
        MapLibre.getInstance(this)
    }
}
