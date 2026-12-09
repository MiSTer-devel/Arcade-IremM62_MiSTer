library IEEE;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.video_controller_pkg.all;
use work.platform_variant_pkg.all;

entity iremm62_video_controller is
  port
  (
    -- clocking etc
    video_i       : in from_VIDEO_t;
    hwsel         : in HWSEL_t;
    palmode       : in std_logic;
    hires         : in std_logic;

    -- video input data
    rgb_i         : in RGB_t;
    topbottom_mask: in std_logic;
    flip          : in std_logic;
    y_raw         : out std_logic_vector(10 downto 0);
    video_ctl_spr_o : out from_VIDEO_CTL_t;

    -- control signals (out)
    video_ctl_o   : out from_VIDEO_CTL_t;

    -- video output control & data
    video_o       : out to_VIDEO_t
  );
end iremm62_video_controller;

architecture SYN of iremm62_video_controller is

  alias clk       : std_logic is video_i.clk;
  alias clk_ena   : std_logic is video_i.clk_ena;
  alias reset     : std_logic is video_i.reset;
  alias hs_offset : std_logic_vector(3 downto 0) is video_i.hs_offset;
  alias vs_offset : std_logic_vector(3 downto 0) is video_i.vs_offset;
 
  signal hcnt                   : unsigned(9 downto 0);
  signal vcnt                   : unsigned(8 downto 0);
  signal vsync_start            : unsigned(8 downto 0);
  signal hsync                  : std_logic;
  signal vsync                  : std_logic;
  signal hblank                 : std_logic; -- hblank mux
  signal hblank1                : std_logic; -- normal hblank
  signal hblank2                : std_logic; -- shifted hblank for some games
  signal vblank                 : std_logic;

  -- screen flip: the picture is turned over in both axes. Vertically the
  -- line counter given to the tilemaps and sprites runs backwards;
  -- horizontally each line goes through a line buffer and is read out
  -- backwards one line later (so the lines are rendered one line ahead).
  type line_buf_t is array (0 to 1023) of std_logic_vector(29 downto 0);
  signal line_buf               : line_buf_t;
  signal lb_bank                : std_logic := '0';
  signal lb_wa, lb_ra           : unsigned(9 downto 0);
  signal lb_q                   : std_logic_vector(29 downto 0);
  signal hpos                   : unsigned(8 downto 0);
  signal hmirror                : unsigned(8 downto 0);
  signal hblank_r               : std_logic;
  signal flip_l                 : std_logic := '0';
  signal vflip                  : unsigned(8 downto 0);
  signal rgb_sel                : RGB_t;
begin

  -------------------
  -- Video scanner --
  -------------------
  --  hcnt [x080..x0FF-x100..x1FF] => 128+256 = 384 pixels,  384/6.144Mhz => 1 line is 62.5us (16.000KHz) (lores)
  --  hcnt [x080..x0FF-x100..x27F] => 128+384 = 512 pixels,  512/8.192Mhz => 1 line is 62.5us (16.000KHz) (hires)
  --  vcnt [x0E6..x0FF-x100..x1FF] =>  26+256 = 282 lines, 1 frame is 260 x 62.5us = 17.625ms (56.74Hz)

  vsync_start <= '0'&x"F4" when palmode = '0' else '0'&x"DC";

  process (reset, clk, clk_ena)
  begin
    if reset='1' then
      hcnt  <= (others=>'0');
      vcnt  <= '0'&X"FC";
    elsif rising_edge(clk) and clk_ena = '1'then
      hcnt <= hcnt + 1;
      if (hires = '0' and hcnt = "01"&x"FF") or hcnt = "10"&x"7F" then
        hcnt <= "00"&x"80";
        vcnt <= vcnt + 1;
        if vcnt = '1'&x"FF" then
          if palmode = '1' then
            vcnt <= '0'&x"C8";  -- 312 lines/PAL 50 Hz
          else
            vcnt <= '0'&x"E6";  -- from M52 schematics
          end if;
        end if;
      end if;
    end if;
  end process;

  process (reset, clk, clk_ena)
  begin
    if reset = '1' then
      hsync <= '0';
      vsync <= '0';
      hblank1 <= '1';
      hblank2 <= '1';
      vblank <= '1';
    elsif rising_edge(clk) and clk_ena = '1' then
      -- display blank
      if hcnt = "00"&x"FF" then
        hblank1 <= '0';
        if vcnt = '1'&x"00" and topbottom_mask = '0' then
          vblank <= '0';
        end if;
        if vcnt = '1'&x"08" then
          vblank <= '0';
        end if;
      end if;
      if (hires = '0' and hcnt = "01"&x"FF") or hcnt = "10"&x"7F" then
        hblank1 <= '1';
      end if;
      -- alternate blanking to hide hscroll garbage
      if hcnt = "01"&x"07" then
        hblank2 <= '0';
      end if;
      if hcnt = "00"&x"87" then
        hblank2 <= '1';
        if vcnt = '1'&x"F7" and topbottom_mask = '1' then
          vblank <= '1';
        end if;
        if vcnt = '1'&x"FF" then
          vblank <= '1';
        end if;
      end if;

      -- display sync
      if hcnt = ("00"&x"9C" + unsigned(resize(signed(hs_offset), hcnt'length))) then
        hsync <= '1';
        if vcnt = (vsync_start + unsigned(resize(signed(vs_offset), vcnt'length))) then
          vsync <= '1';
        end if;
        if vcnt = (vsync_start + 3 + unsigned(resize(signed(vs_offset), vcnt'length))) then
          vsync <= '0';
        end if;
      end if;
      if hcnt = ("00"&x"C2" + unsigned(resize(signed(hs_offset), hcnt'length))) then
        hsync <= '0';
      end if;

      -- registered rgb output
      if hblank = '1' or vblank = '1' then
        video_o.rgb <= RGB_BLACK;
        --video_o.rgb <= RGB_RED;
      else
        video_o.rgb <= rgb_sel;
      end if;

        video_o.hsync <= hsync;
        video_o.vsync <= vsync;
        video_o.hblank <= hblank;
        video_o.vblank <= vblank;

    end if;
  end process;

  hblank <= hblank2 when hwsel = HW_KIDNIKI else hblank1;

  -- position in the line (0 at hcnt 080) and its mirror about the visible part
  hpos    <= resize(hcnt - 16#80#, 9);
  hmirror <= to_unsigned(16#08D#, 9) - hpos - 1 when hwsel = HW_KIDNIKI else
             to_unsigned(16#07F#, 9) - hpos - 1 when hires = '1' else
             to_unsigned(16#1FF#, 9) - hpos - 1;
  lb_wa <= lb_bank & hpos;
  lb_ra <= (not lb_bank) & hmirror;

  process (clk, clk_ena)
  begin
    if rising_edge(clk) and clk_ena = '1' then
      line_buf(to_integer(lb_wa)) <= rgb_i.r & rgb_i.g & rgb_i.b;
      lb_q <= line_buf(to_integer(lb_ra));
      -- swap the halves at the end of each visible line
      hblank_r <= hblank;
      if hblank_r = '0' and hblank = '1' then
        lb_bank <= not lb_bank;
      end if;
      -- take a new flip setting only between frames
      if vcnt = '0'&x"F0" then
        flip_l <= flip;
      end if;
    end if;
  end process;

  rgb_sel <= (r => lb_q(29 downto 20), g => lb_q(19 downto 10), b => lb_q(9 downto 0)) when flip_l = '1' else rgb_i;

  -- rendered line: visible lines are 100-1FF; one line ahead when flipped
  vflip <= to_unsigned(16#0FE#, 9) - vcnt;
  video_ctl_o.stb <= '1';
  video_ctl_o.x <= '0'&std_logic_vector(hcnt);
  video_ctl_o.y <= "00"&std_logic_vector(vflip) when flip_l = '1' else "00"&std_logic_vector(vcnt);
  y_raw <= "00"&std_logic_vector(vcnt);
  -- sprites are worked out a line ahead into their line buffer, so when the
  -- lines run backwards they are given the line two above
  video_ctl_spr_o.stb <= '1';
  video_ctl_spr_o.x <= '0'&std_logic_vector(hcnt);
  video_ctl_spr_o.y <= "00"&std_logic_vector(vflip - 2) when flip_l = '1' else "00"&std_logic_vector(vcnt);
  video_ctl_spr_o.hblank <= hblank;
  video_ctl_spr_o.vblank <= vblank;
  video_ctl_spr_o.clk <= clk;
  video_ctl_spr_o.clk_ena <= clk_ena;
  video_ctl_spr_o.video_h_offset <= 0;
  -- blank signal goes to tilemap/spritectl
  video_ctl_o.hblank <= hblank;
  video_ctl_o.vblank <= vblank;

  -- pass-through for tile/bitmap & sprite controllers
  video_ctl_o.clk <= clk;
  video_ctl_o.clk_ena <= clk_ena;

  -- for video DACs and TFT output
  video_o.clk <= clk;

end SYN;
