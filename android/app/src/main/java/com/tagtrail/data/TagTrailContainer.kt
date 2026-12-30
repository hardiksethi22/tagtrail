package com.tagtrail.data

import android.content.Context
import com.tagtrail.core.TagTrailController

object TagTrailContainer {
    fun create(context: Context): TagTrailController = TagTrailRepository(context.applicationContext)
}
