`timescale 1ns / 1ps
module tb_ad_census;
    localparam int W=269, H=5, FRAMES=5, PIXELS=W*H, WORDS=PIXELS*17;
    bit clk=0;
    always #5 clk=~clk;
    bit rst_n, s_valid, s_sof, s_eol;
    bit [8:0] cfg_alpha;
    bit [7:0] s_left_gray, s_right_gray;
    wire s_ready, m_valid, m_ready, m_sof, m_eol, m_last_group;
    wire [$clog2(W)-1:0] m_x;
    wire [$clog2(H)-1:0] m_y;
    wire [7:0] m_disp_base, m_invalid;
    wire [63:0] m_cost;
    ad_census #(.IMG_WIDTH(W),.IMG_HEIGHT(H)) dut (.*);
    bit [7:0] left_image[FRAMES][PIXELS], right_image[FRAMES][PIXELS];
    int alphas[FRAMES]='{0,128,256,511,37};
    bit [31:0] random_data=32'h9cdf5961, random_ready=32'h52e395ad;
    bit force_backpressure;
    assign m_ready=rst_n && !force_backpressure && (random_ready[0] || random_ready[3]);
    function automatic bit [31:0] next_random(input bit [31:0] bits);
        return {bits[30:0],bits[31]^bits[21]^bits[1]^bits[0]};
    endfunction
    always @(negedge clk) random_ready <= next_random(random_ready);
    task automatic init_images;
        for (int f=0;f<FRAMES;f++) begin
            for (int y=0;y<H;y++) for (int x=0;x<W;x++) begin
                int p;
                p=y*W+x;
                random_data=next_random(random_data);
                left_image[f][p]=random_data[15:8];
                random_data=next_random(random_data);
                right_image[f][p]=random_data[7:0];
                if (x>=6 && x<=8 && y>=1 && y<=3) begin
                    left_image[f][p]=(x==7 && y==2)?8'd0:8'd255;
                    right_image[f][p]=~left_image[f][p];
                end
            end
        end
    endtask
    task automatic send_frame(input int f);
        for (int p=0;p<PIXELS;p++) begin
            @(negedge clk);
            if (p%19==8) begin
                s_valid=0;
                repeat (2) @(negedge clk);
            end
            s_valid=1;
            s_sof=(p==0);
            s_eol=(p%W==W-1);
            s_left_gray=left_image[f][p];
            s_right_gray=right_image[f][p];
            cfg_alpha=(p==0)?alphas[f]:(p*11+79)%512;
            do @(posedge clk); while (!s_ready);
        end
    endtask
    function automatic int expected_cost(input int f,x,y,d);
        int lp,rp,ad,hamming,alpha;
        lp=y*W+x;
        rp=lp-d;
        ad=int'(left_image[f][lp])-int'(right_image[f][rp]);
        if (ad<0) ad=-ad;
        hamming=0;
        for (int dy=-1;dy<=1;dy++) for (int dx=-1;dx<=1;dx++) begin
            if ((dx!=0 || dy!=0) &&
                (left_image[f][lp+dy*W+dx]>left_image[f][lp]) !=
                (right_image[f][rp+dy*W+dx]>right_image[f][rp])) hamming++;
        end
        alpha=(alphas[f]>256)?256:alphas[f];
        expected_cost = (ad*(256-alpha) + hamming*alpha) / 256;
    endfunction

    localparam XW=$clog2(W), YW=$clog2(H);
    localparam PAYLOAD_BITS=XW+YW+8+8+64+3;
    wire [PAYLOAD_BITS-1:0] payload={m_x,m_y,m_disp_base,m_invalid,m_cost,m_sof,m_eol,m_last_group};
    logic [PAYLOAD_BITS-1:0] stalled_payload;
    bit was_stalled, saw_input_backpressure;
    bit [128:0] checked_disparities;
    int checked_words, stalls;
    always @(posedge clk) begin
        if (!rst_n) begin
            checked_words=0;
            stalls=0;
            was_stalled=0;
            saw_input_backpressure=0;
            checked_disparities=0;
        end else begin
            if (was_stalled && (m_valid !== 1'b1 || payload !== stalled_payload))
                $fatal(1,"Changed stalled output at group %0d",checked_words);
            was_stalled=m_valid && !m_ready;
            stalled_payload=payload;
            if (was_stalled) stalls++;
            if (s_valid && !s_ready) saw_input_backpressure=1;
            if (m_valid && m_ready) begin
                int f,x,y,g;
                if (checked_words>=FRAMES*WORDS) $fatal(1,"Extra output after final frame");
                f=checked_words/WORDS;
                x=(checked_words/17)%W;
                y=(checked_words/(17*W))%H;
                g=checked_words%17;
                if (m_x!==XW'(x) || m_y!==YW'(y) || m_disp_base!==8'(8*g) ||
                    m_sof!==(x==0 && y==0 && g==0) || m_eol!==(x==W-1 && g==16) || m_last_group!==(g==16))
                    $fatal(1,"Bad metadata x=%0d y=%0d group=%0d",x,y,g);
                for (int lane=0;lane<8;lane++) begin
                    int d,c;
                    bit invalid;
                    d=g*8+lane;
                    invalid=(x==0 || x==W-1 || y==0 || y==H-1 || d>128 || x-d<1);
                    c=0;
                    if (!invalid) begin
                        checked_disparities[d]=1;
                        c=expected_cost(f,x,y,d);
                    end
                    if (m_invalid[lane]!==invalid || m_cost[lane*8+:8]!==8'(c))
                        $fatal(1,"f=%0d x=%0d y=%0d d=%0d want=%0d/%0b got=%0d/%0b",
                               f,x,y,d,c,invalid,m_cost[lane*8+:8],m_invalid[lane]);
                end
                checked_words++;
            end
        end
    end
    initial begin
        init_images();
        repeat (4) @(negedge clk);
        rst_n=1;
        fork : abort_frame
            send_frame(0);
            begin
                wait(m_valid && m_x==129 && m_y==1 && m_disp_base==128);
                @(negedge clk);
                force_backpressure=1;
                repeat (40) @(negedge clk);
                if (!m_valid || m_x!=129 || m_y!=1 || m_disp_base!=128)
                    $fatal(1,"Failed to hold d=128 across backpressure");
                rst_n=0;
            end
        join_any
        disable abort_frame;
        if (rst_n) $fatal(1,"Abort did not execute");
        s_valid=0;
        repeat (4) @(negedge clk);
        if (m_valid!==0) $fatal(1,"Reset did not clear pending output");
        force_backpressure=0;
        rst_n=1;
        for (int f=0;f<FRAMES;f++) send_frame(f);
        @(negedge clk);
        s_valid=0;
        wait(checked_words==FRAMES*WORDS);
        repeat (12) @(negedge clk);
        if (m_valid!==0 || !s_ready || !saw_input_backpressure || stalls==0 || !(&checked_disparities))
            $fatal(1,"Flush, idle, backpressure or disparity coverage failed");
        $display("TB_AD_CENSUS_PASS frames=%0d groups=%0d lane_checks=%0d stalls=%0d",FRAMES,checked_words,checked_words*8,stalls);
        $finish;
    end
    initial begin
        #4_000_000;
        $fatal(1,"Simulation timeout at group %0d",checked_words);
    end
endmodule
