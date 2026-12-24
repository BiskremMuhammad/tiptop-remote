pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositoriesMode = RepositoriesMode.FAIL_ON_PROJECT_REPOS
    repositories { google(); mavenCentral() }
}
rootProject.name = "Tiptop"
include(":app")

// Build products stay out of this folder, as for the other apps.
val cache = File(System.getProperty("user.home"), "Library/Caches")
if (cache.isDirectory) gradle.beforeProject { layout.buildDirectory = File(cache, "Tiptop/android/${if (this == rootProject) "root" else name}") }
