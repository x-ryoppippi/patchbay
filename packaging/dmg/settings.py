import os.path
import subprocess

app = defines["app"]
app_name = os.path.basename(app)
background = defines["background"]

format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}

window_rect = ((200, 200), (660, 400))
icon_size = 128
text_size = 13
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
icon_locations = {
    app_name: (165, 175),
    "Applications": (495, 175),
}


def create_hook(mount_point, _options):
    bundle = os.path.join(mount_point, app_name)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], check=True)
